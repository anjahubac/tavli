#!/usr/bin/env python3
"""Report how many recipe ingredient names the shared food catalog links.

The catalog is read from the seed migrations in supabase/migrations (shared
`foods` names and `food_aliases`, household rows ignored). A name counts as
covered when `ingredientKey(name)` equals exactly one shared food's name or
alias, the same rule as `AliasFoodMatcher` in lib/domain/food_matcher.dart.
Names that match two foods are reported as ambiguous, never as covered.

Ingredient names can come from:

  *.jsonl  traces with `ingredients: [{name: ...}]` (evals/capstone/traces)
  *.csv    a `name` column and an optional `count` column
  *.txt    one name per line

Real recipes: run this read-only query in the Supabase SQL editor of the
environment you want to measure, download the result as CSV and pass the file.
It exports only ingredient names and how often they occur, no recipe or
household data:

  select lower(trim(i->>'name')) as name, count(*) as count
  from public.recipes r, jsonb_array_elements(r.ingredients) i
  where jsonb_typeof(r.ingredients) = 'array' and i ? 'name'
  group by 1 order by 2 desc;

Usage:

  python3 scripts/catalog_coverage.py NAMES [NAMES ...] [--min PERCENT]

With --min the script exits with status 1 when coverage is below PERCENT.
"""

from __future__ import annotations

import argparse
import csv
import json
import re
import sys
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MIGRATIONS = ROOT / "supabase" / "migrations"

_INSERT = re.compile(r"insert\s+into\s+public\.(foods|food_aliases)\s*\(([^)]*)\)\s*values", re.I)


def ingredient_key(name: str) -> str:
    """Same as `ingredientKey` in lib/domain/shopping_sync.dart."""
    return re.sub(r"\s+", " ", name.strip().lower())


def _sql_values(text: str) -> list[list[str | None]]:
    """Split a VALUES list of literal tuples; `null` becomes None."""
    rows: list[list[str | None]] = []
    row: list[str | None] | None = None
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if row is None:
            if c == "(":
                row, token, quoted = [], "", False
            elif c == ";" or text.startswith("on conflict", i):
                break
            i += 1
            continue
        if c == "'":
            end = i + 1
            value = ""
            while True:
                j = text.index("'", end)
                value += text[end:j]
                if j + 1 < n and text[j + 1] == "'":
                    value += "'"
                    end = j + 2
                    continue
                break
            token, quoted = value, True
            i = j + 1
            continue
        if c in ",)":
            raw = token if quoted else token.strip()
            row.append(None if not quoted and raw.lower() == "null" else raw)
            token, quoted = "", False
            if c == ")":
                rows.append(row)
                row = None
            i += 1
            continue
        if c == "(":  # function call such as now()
            depth = 1
            token += c
            i += 1
            while depth and i < n:
                depth += {"(": 1, ")": -1}.get(text[i], 0)
                token += text[i]
                i += 1
            continue
        token += c
        i += 1
    return rows


@dataclass
class Catalog:
    names: dict[str, str] = field(default_factory=dict)  # food id -> name
    keys: dict[str, set[str]] = field(default_factory=dict)  # key -> food ids

    def add(self, key: str, food_id: str) -> None:
        self.keys.setdefault(ingredient_key(key), set()).add(food_id)

    def match(self, name: str) -> set[str]:
        return self.keys.get(ingredient_key(name), set())


def load_catalog(migrations: Path = MIGRATIONS) -> Catalog:
    catalog = Catalog()
    aliases: list[tuple[str, str]] = []
    for path in sorted(migrations.glob("*.sql")):
        text = path.read_text(encoding="utf-8")
        for m in _INSERT.finditer(text):
            table = m.group(1).lower()
            columns = [c.strip() for c in m.group(2).split(",")]
            for values in _sql_values(text[m.end():]):
                row = dict(zip(columns, values))
                if row.get("household_id") is not None:
                    continue
                if table == "foods":
                    catalog.names[row["id"]] = row["name"]
                else:
                    aliases.append((row["alias_normalized"] or row["alias"], row["food_id"]))
    for food_id, name in catalog.names.items():
        catalog.add(name, food_id)
    for alias, food_id in aliases:
        if food_id in catalog.names:
            catalog.add(alias, food_id)
    return catalog


def read_names(path: Path) -> Counter[str]:
    names: Counter[str] = Counter()
    suffix = path.suffix.lower()
    with path.open(encoding="utf-8-sig", newline="") as source:
        if suffix == ".jsonl":
            for line in source:
                if not line.strip():
                    continue
                record = json.loads(line)
                ingredients = record.get("ingredients")
                if not isinstance(ingredients, list):
                    continue
                for item in ingredients:
                    if isinstance(item, dict) and isinstance(item.get("name"), str):
                        names[ingredient_key(item["name"])] += 1
        elif suffix == ".csv":
            for row in csv.DictReader(source):
                name = ingredient_key(row.get("name") or "")
                if name:
                    names[name] += int(row.get("count") or 1)
        else:
            for line in source:
                name = ingredient_key(line)
                if name:
                    names[name] += 1
    names.pop("", None)
    return names


@dataclass
class Report:
    total: int
    covered: int
    missing: Counter[str]
    ambiguous: dict[str, list[str]]

    @property
    def percent(self) -> float:
        return 100.0 * self.covered / self.total if self.total else 100.0


def measure(names: Counter[str], catalog: Catalog) -> Report:
    covered = 0
    missing: Counter[str] = Counter()
    ambiguous: dict[str, list[str]] = {}
    for name, count in names.items():
        foods = catalog.match(name)
        if len(foods) == 1:
            covered += count
        elif foods:
            ambiguous[name] = sorted(catalog.names[f] for f in foods)
        else:
            missing[name] += count
    return Report(sum(names.values()), covered, missing, ambiguous)


def render(report: Report, sources: list[str], foods: int) -> str:
    lines = [
        "# Pokrivenost kataloga namirnica",
        "",
        f"Izvori: {', '.join(sources)}",
        f"Namirnica u katalogu: {foods}",
        "",
        f"Povezano: {report.covered} od {report.total} sastojaka ({report.percent:.1f}%)",
        f"Različitih naziva bez para: {len(report.missing)}",
        "",
    ]
    if report.missing:
        lines += ["## Bez para", "", "| Naziv | Puta |", "| --- | --- |"]
        lines += [f"| {n} | {c} |" for n, c in sorted(report.missing.items(), key=lambda x: (-x[1], x[0]))]
        lines.append("")
    if report.ambiguous:
        lines += ["## Dvosmisleno (više namirnica)", "", "| Naziv | Namirnice |", "| --- | --- |"]
        lines += [f"| {n} | {', '.join(f)} |" for n, f in sorted(report.ambiguous.items())]
        lines.append("")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("names", type=Path, nargs="+")
    parser.add_argument("--migrations", type=Path, default=MIGRATIONS)
    parser.add_argument("--min", type=float, dest="minimum")
    args = parser.parse_args(argv)
    catalog = load_catalog(args.migrations)
    names: Counter[str] = Counter()
    for path in args.names:
        names.update(read_names(path))
    report = measure(names, catalog)
    print(render(report, [p.name for p in args.names], len(catalog.names)))
    if args.minimum is not None and report.percent < args.minimum:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
