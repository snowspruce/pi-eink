"""Contract files (OpenAPI 3.1 + JSON Schema 2020-12) loader and subset validator.

The viewer test suite and the G1 gate run with the standard library only, so this
module implements the JSON Schema keywords the `/api/v1` contract actually uses
instead of pulling in `jsonschema`.  Anything the contract needs beyond this subset
(`$ref` local/cross-file, type, const, enum, required, properties,
additionalProperties, items, minItems, maxItems, minLength, pattern, minimum,
maximum, allOf, anyOf, oneOf, not) must be added here together with a test in
`viewer/test_contract.py`.

Contract sources:
  docs/api/native_api_v1.openapi.json   — OpenAPI 3.1 paths/operations, $refs schemas
  docs/api/native_api_v1.schemas.json   — JSON Schema 2020-12 `$defs` payload schemas
"""

from __future__ import annotations

import json
import re
from pathlib import Path

DOCS_API = Path(__file__).resolve().parent.parent / "docs" / "api"
OPENAPI_FILE = DOCS_API / "native_api_v1.openapi.json"
SCHEMAS_FILE = DOCS_API / "native_api_v1.schemas.json"


def load_json(path) -> dict:
    return json.loads(Path(path).read_text(encoding="utf-8"))


def collect_refs(node) -> list:
    """Every `$ref` string anywhere inside a JSON document."""
    out = []
    if isinstance(node, dict):
        ref = node.get("$ref")
        if isinstance(ref, str):
            out.append(ref)
        for value in node.values():
            out.extend(collect_refs(value))
    elif isinstance(node, list):
        for value in node:
            out.extend(collect_refs(value))
    return out


def resolve_ref(node, ref: str, base_file):
    """Resolve a local or sibling-file `$ref` starting from `node`; None if absent."""
    if not isinstance(ref, str):
        return None
    file_part, _sep, pointer = ref.partition("#")
    if file_part:
        target = (Path(base_file).resolve().parent / file_part).resolve()
        try:
            node = json.loads(target.read_text(encoding="utf-8"))
        except Exception:
            return None
    current = node
    for raw in pointer.split("/"):
        if raw == "":
            continue
        key = raw.replace("~1", "/").replace("~0", "~")
        if isinstance(current, dict) and key in current:
            current = current[key]
        elif (isinstance(current, list) and key.isdigit()
              and int(key) < len(current)):
            current = current[int(key)]
        else:
            return None
    return current


def _json_type_ok(value, want: str) -> bool:
    if want == "object":
        return isinstance(value, dict)
    if want == "array":
        return isinstance(value, list)
    if want == "string":
        return isinstance(value, str)
    if want == "boolean":
        return isinstance(value, bool)
    if want == "null":
        return value is None
    if want == "integer":
        if isinstance(value, bool):
            return False
        if isinstance(value, int):
            return True
        return isinstance(value, float) and value.is_integer()
    if want == "number":
        return not isinstance(value, bool) and isinstance(value, (int, float))
    return False


class SchemaValidator:
    """Validates payloads against `docs/api/native_api_v1.schemas.json` `$defs`."""

    def __init__(self, schemas_path=None):
        self.schemas_path = Path(schemas_path or SCHEMAS_FILE).resolve()
        self._docs = {self.schemas_path: load_json(self.schemas_path)}
        self.schemas = self._docs[self.schemas_path]

    def _doc(self, path: Path) -> dict:
        if path not in self._docs:
            self._docs[path] = load_json(path)
        return self._docs[path]

    def defs(self) -> dict:
        return self.schemas.get("$defs") or {}

    def schema(self, name: str):
        """Return the schema object for `$defs/<name>` (or the raw dict/ref given)."""
        if isinstance(name, dict):
            return name
        defs = self.defs()
        if name not in defs:
            raise KeyError("unknown schema %r" % name)
        return {"$ref": "#/$defs/%s" % name}

    def validate(self, payload, schema) -> list:
        """Return a list of human-readable errors (empty list means valid)."""
        errors: list = []
        self._check(payload, self.schema(schema), self.schemas_path, "$", errors, 0)
        return errors

    def is_valid(self, payload, schema) -> bool:
        return not self.validate(payload, schema)

    def assert_valid(self, payload, schema, label: str = "") -> None:
        errors = self.validate(payload, schema)
        if errors:
            prefix = (label + ": ") if label else ""
            raise AssertionError("%sinvalid %s: %s"
                                 % (prefix, schema, "; ".join(errors[:8])))

    def _resolve(self, ref, base_path: Path):
        file_part, _sep, _pointer = ref.partition("#")
        if file_part:
            target = (base_path.parent / file_part).resolve()
            if not target.exists():
                return None, None
            doc = self._doc(target)
        else:
            target = base_path
            doc = self._doc(base_path)
        return resolve_ref(doc, ref, base_path), target

    def _check(self, value, schema, base_path: Path, where: str, errors: list,
               depth: int) -> None:
        if depth > 40:
            errors.append("%s: $ref nesting too deep" % where)
            return
        if schema is True:
            return
        if schema is False:
            errors.append("%s: schema is false" % where)
            return
        if not isinstance(schema, dict):
            errors.append("%s: schema must be an object" % where)
            return
        if "$ref" in schema:
            target, target_path = self._resolve(schema["$ref"], base_path)
            if target is None:
                errors.append("%s: unresolved $ref %s" % (where, schema["$ref"]))
            else:
                self._check(value, target, target_path, where, errors, depth + 1)
            siblings = {key: item for key, item in schema.items() if key != "$ref"}
            if siblings:
                self._check(value, siblings, base_path, where, errors, depth + 1)
            return
        if "type" in schema:
            wanted = schema["type"]
            types = wanted if isinstance(wanted, list) else [wanted]
            if not any(_json_type_ok(value, item) for item in types):
                errors.append("%s: expected type %s, got %s"
                              % (where, "/".join(str(t) for t in types),
                                 type(value).__name__))
                return
        if "const" in schema and value != schema["const"]:
            errors.append("%s: expected const %r, got %r"
                          % (where, schema["const"], value))
        if "enum" in schema and value not in schema["enum"]:
            errors.append("%s: value %r not in enum %r"
                          % (where, value, schema["enum"]))
        if isinstance(value, str):
            if "minLength" in schema and len(value) < schema["minLength"]:
                errors.append("%s: string shorter than %d" % (where, schema["minLength"]))
            pattern = schema.get("pattern")
            if isinstance(pattern, str) and re.search(pattern, value) is None:
                errors.append("%s: string does not match %r" % (where, pattern))
        if _json_type_ok(value, "number"):
            if "minimum" in schema and value < schema["minimum"]:
                errors.append("%s: %r below minimum %r" % (where, value, schema["minimum"]))
            if "maximum" in schema and value > schema["maximum"]:
                errors.append("%s: %r above maximum %r" % (where, value, schema["maximum"]))
        if isinstance(value, dict):
            props = schema.get("properties") or {}
            for key in schema.get("required") or []:
                if key not in value:
                    errors.append("%s: missing required property %r" % (where, key))
            extra = schema.get("additionalProperties", True)
            for key, item in value.items():
                if key in props:
                    self._check(item, props[key], base_path,
                                "%s.%s" % (where, key), errors, depth + 1)
                elif extra is False:
                    errors.append("%s: unexpected property %r" % (where, key))
                elif isinstance(extra, dict):
                    self._check(item, extra, base_path,
                                "%s.%s" % (where, key), errors, depth + 1)
        if isinstance(value, list):
            if "minItems" in schema and len(value) < schema["minItems"]:
                errors.append("%s: array shorter than %d items"
                              % (where, schema["minItems"]))
            if "maxItems" in schema and len(value) > schema["maxItems"]:
                errors.append("%s: array longer than %d items"
                              % (where, schema["maxItems"]))
            items = schema.get("items")
            if isinstance(items, dict):
                for index, item in enumerate(value):
                    self._check(item, items, base_path,
                                "%s[%d]" % (where, index), errors, depth + 1)
        for sub in schema.get("allOf") or []:
            self._check(value, sub, base_path, where, errors, depth + 1)
        for keyword in ("anyOf", "oneOf"):
            subs = schema.get(keyword)
            if not isinstance(subs, list):
                continue
            matched = 0
            for sub in subs:
                sub_errors: list = []
                self._check(value, sub, base_path, where, sub_errors, depth + 1)
                if not sub_errors:
                    matched += 1
            if keyword == "anyOf" and matched == 0:
                errors.append("%s: does not match any of anyOf" % where)
            if keyword == "oneOf" and matched != 1:
                errors.append("%s: matches %d oneOf branches (expected 1)"
                              % (where, matched))
        not_schema = schema.get("not")
        if isinstance(not_schema, dict):
            sub_errors = []
            self._check(value, not_schema, base_path, where, sub_errors, depth + 1)
            if not sub_errors:
                errors.append("%s: matches forbidden 'not' schema" % where)
