"""Opt-in TypeSafe System One adapter. No network access until decide().

Talks to TypeSafe directly (`jev[:<model>]`, POST /systemone).
"""

import base64
import os
from time import perf_counter
from uuid import uuid4

import httpx

from .structured import answers, levels, validate


def systemone_questions(questions):
    items = {}
    for q in questions:
        item = {"instructions": q.instructions, "type": q.kind}
        if q.kind == "predicate":
            item["type"] = "noul"
        elif q.kind == "choice":
            item["criteria"] = {option: option for option in q.options}
        else:
            item["criteria"] = levels(q)
        items[q.name] = item
    return items


def systemone_answers(questions, reply, backend, start):
    """Answers from a System One reply; ValueError when it is malformed."""
    table = reply.get("answers") if isinstance(reply, dict) else None
    if not isinstance(table, dict):
        raise ValueError("System One reply has no answers object")
    rows = []
    for name, row in table.items():
        if not isinstance(row, dict):
            raise ValueError("Invalid decision answer")
        if row.get("type") == "noul":
            if "noul" not in row:
                raise ValueError("Missing noul in decision answer")
            row = {"type": "predicate", "probability": row["noul"]}
        rows.append(dict(row, name=name))
    return answers(questions, rows, backend, start)


class JevDecider:
    def __init__(self, model="jev-latest", *, api_key=None, base_url="https://api.typesafe.ai/v1"):
        self.model = model
        self.api_key = api_key
        self.base_url = base_url.rstrip("/")
        self.name = f"typesafe:{model}"

    async def decide(self, questions, *, text="", images=(), state=None):
        if not questions:
            return []
        validate(questions)
        key = self.api_key or os.environ["TYPESAFE_API_KEY"]
        start = perf_counter()
        evidence = {"text": text, "context": state or {}}
        body = {"model": self.model, "state": evidence, "questions": systemone_questions(questions)}
        if images:
            assets = {
                str(uuid4()): {
                    "type": "image",
                    "format": "jpg",
                    "data_base64": base64.b64encode(f.jpeg).decode("ascii"),
                }
                for f in images
            }
            evidence["frames"] = list(assets)
            body["assets"] = assets
        headers = {"Authorization": f"Bearer {key}"}
        if images:
            headers["TypeSafe-Danger-Zone-Images"] = "true"
        async with httpx.AsyncClient(timeout=30) as client:
            response = await client.post(
                f"{self.base_url}/systemone",
                json=body,
                headers=headers,
            )
            response.raise_for_status()
            return systemone_answers(questions, response.json(), self.name, start)


def create(model, config):
    return JevDecider(
        model or "jev-latest",
        api_key=config.api_key("typesafe"),
        base_url=config.base_url("typesafe") or "https://api.typesafe.ai/v1",
    )
