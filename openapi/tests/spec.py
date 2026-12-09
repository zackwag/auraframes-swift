"""Load the OpenAPI document and validate live responses against it.

Validation output never includes response values, only JSON paths, the failing
keyword and the observed JSON type, so reports are safe to share.
"""

from __future__ import annotations

from pathlib import Path
from typing import Any

import yaml
from jsonschema import Draft202012Validator, FormatChecker
from referencing import Registry, Resource
from referencing.jsonschema import DRAFT202012

SPEC_PATH = Path(__file__).resolve().parent.parent / "openapi.yaml"
SPEC_URI = "urn:aura-openapi"


def _escape(token: str) -> str:
    return token.replace("~", "~0").replace("/", "~1")


def json_type(value: Any) -> str:
    if value is None:
        return "null"
    if isinstance(value, bool):
        return "boolean"
    if isinstance(value, int):
        return "integer"
    if isinstance(value, float):
        return "number"
    if isinstance(value, str):
        return "string"
    if isinstance(value, list):
        return "array"
    return "object"


class Spec:
    def __init__(self, path: Path = SPEC_PATH) -> None:
        self.doc = yaml.safe_load(path.read_text())
        resource = Resource(contents=self.doc, specification=DRAFT202012)
        self.registry = Registry().with_resource(SPEC_URI, resource)

    # ---- lookup ----

    def pointer(self, ptr: str) -> Any:
        node: Any = self.doc
        for raw in ptr.lstrip("#/").split("/"):
            token = raw.replace("~1", "/").replace("~0", "~")
            node = node[token]
        return node

    def operation(self, path: str, method: str) -> dict:
        return self.doc["paths"][path][method]

    def operation_ids(self) -> set[str]:
        ids = set()
        for item in self.doc["paths"].values():
            for method, op in item.items():
                if method in ("get", "post", "put", "patch", "delete") and "operationId" in op:
                    ids.add(op["operationId"])
        return ids

    def response_schema_pointer(self, path: str, method: str, status: str = "200") -> str | None:
        response = self.operation(path, method)["responses"][status]
        base = f"#/paths/{_escape(path)}/{method}/responses/{status}"
        if "$ref" in response:
            base = response["$ref"]
            response = self.pointer(base)
        if "content" not in response:
            return None
        return f"{base}/content/application~1json/schema"

    # ---- validation ----

    def errors(self, instance: Any, schema_pointer: str, limit: int = 50) -> list[str]:
        validator = Draft202012Validator(
            {"$ref": SPEC_URI + schema_pointer},
            registry=self.registry,
            format_checker=FormatChecker(),
        )
        out = []
        for err in sorted(validator.iter_errors(instance), key=lambda e: list(e.absolute_path)):
            where = "$" + "".join(f"[{p}]" if isinstance(p, int) else f".{p}" for p in err.absolute_path)
            expected = err.validator_value if err.validator in ("type", "format", "enum", "required") else "..."
            out.append(f"{where}: {err.validator}={expected!r} (got {json_type(err.instance)})")
            if len(out) >= limit:
                out.append("... more errors truncated")
                break
        return out

    # ---- drift: keys present live but not declared in the spec ----

    def _resolve(self, schema: dict) -> dict:
        seen = 0
        while "$ref" in schema and seen < 20:
            schema = self.pointer(schema["$ref"])
            seen += 1
        return schema

    def declared(self, schema: dict) -> tuple[dict, dict | None, bool]:
        """Return (properties, items_schema, open_map) after merging allOf/anyOf/oneOf."""
        schema = self._resolve(schema)
        props: dict = dict(schema.get("properties", {}))
        items = schema.get("items")
        open_map = isinstance(schema.get("additionalProperties"), dict) or schema.get("additionalProperties") is True
        for key in ("allOf", "anyOf", "oneOf"):
            for sub in schema.get(key, []):
                p, i, o = self.declared(sub)
                props.update(p)
                items = items or i
                open_map = open_map or o
        return props, items, open_map

    def undocumented(self, instance: Any, schema_pointer: str) -> dict[str, str]:
        found: dict[str, str] = {}
        self._walk(instance, {"$ref": schema_pointer}, "$", found)
        return found

    def _walk(self, instance: Any, schema: dict, where: str, found: dict[str, str]) -> None:
        props, items, open_map = self.declared(schema)
        if isinstance(instance, dict):
            if not props:
                # Free-form object (`type: object` with no properties) or a map: nothing to compare.
                return
            for key, value in instance.items():
                if key in props:
                    self._walk(value, props[key], f"{where}.{key}", found)
                elif not open_map:
                    found[f"{where}.{key}"] = json_type(value)
        elif isinstance(instance, list) and items:
            for value in instance[:25]:
                self._walk(value, items, f"{where}[]", found)
