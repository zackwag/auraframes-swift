"""Offline checks on the spec itself. No network, no credentials."""

from __future__ import annotations

import re

import pytest
from jsonschema import Draft202012Validator

from spec import SPEC_URI, Spec

SPEC = Spec()
METHODS = ("get", "post", "put", "patch", "delete")
OPERATIONS = [
    (path, method)
    for path, item in SPEC.doc["paths"].items()
    for method in item
    if method in METHODS
]


def _refs(node):
    if isinstance(node, dict):
        if "$ref" in node:
            yield node["$ref"]
        for value in node.values():
            yield from _refs(value)
    elif isinstance(node, list):
        for value in node:
            yield from _refs(value)


def test_every_ref_resolves():
    missing = [ref for ref in set(_refs(SPEC.doc)) if _resolves(ref) is False]
    assert not missing, f"dangling $refs: {sorted(missing)}"


def _resolves(ref: str) -> bool:
    try:
        SPEC.pointer(ref)
    except (KeyError, IndexError, TypeError):
        return False
    return True


def test_operation_ids_unique():
    ids = [SPEC.operation(p, m)["operationId"] for p, m in OPERATIONS]
    dupes = {i for i in ids if ids.count(i) > 1}
    assert not dupes, f"duplicate operationIds: {sorted(dupes)}"


@pytest.mark.parametrize(("path", "method"), OPERATIONS, ids=[f"{m.upper()} {p}" for p, m in OPERATIONS])
def test_path_params_declared(path, method):
    template = set(re.findall(r"\{(\w+)\}", path))
    params = SPEC.doc["paths"][path].get("parameters", []) + SPEC.operation(path, method).get("parameters", [])
    declared = set()
    for p in params:
        p = SPEC.pointer(p["$ref"]) if "$ref" in p else p
        if p["in"] == "path":
            declared.add(p["name"])
    assert template == declared


@pytest.mark.parametrize(("path", "method"), OPERATIONS, ids=[f"{m.upper()} {p}" for p, m in OPERATIONS])
def test_response_schema_compiles(path, method):
    pointer = SPEC.response_schema_pointer(path, method)
    if pointer is None:
        pytest.skip("200 response has no JSON body")
    schema = SPEC.pointer(pointer)
    Draft202012Validator.check_schema(schema)
    # Force full $ref resolution against an empty object.
    list(Draft202012Validator({"$ref": SPEC_URI + pointer}, registry=SPEC.registry).iter_errors({}))


def test_document_is_valid_openapi_3_1():
    from openapi_spec_validator import validate

    validate(SPEC.doc)
