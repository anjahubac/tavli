import json
import tempfile
import unittest
from collections import Counter
from pathlib import Path

from scripts.catalog_coverage import (
    ROOT, ingredient_key, load_catalog, main, measure, read_names,
)

SEED = """
insert into public.foods (
  id, household_id, slug, name, category
) values
  ('f1', null, 'crni-luk', 'crni luk', 'voće i povrće'),
  ('f2', null, 'jaje', 'jaje', 'mlečni proizvodi i jaja'),
  ('f3', null, 'sir', 'sir; 1', 'mlečni'),
  ('h1', 'house', 'moj-luk', 'moj luk', 'ostalo')
on conflict (id) do nothing;

insert into public.food_aliases (
  id, food_id, household_id, alias, alias_normalized, created_at, updated_at
) values
  ('a1', 'f2', null, 'jaja', 'jaja', now(), now()),
  ('a2', 'f1', null, 'luk', 'luk', now(), now()),
  ('a3', 'f2', null, 'Luk', 'luk', now(), now()),
  ('a4', 'f1', 'house', 'kućni', 'kućni', now(), now())
on conflict (id) do nothing;
"""


class CatalogCoverageTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        (self.dir / "m").mkdir()
        (self.dir / "m" / "001_seed.sql").write_text(SEED, encoding="utf-8")
        self.catalog = load_catalog(self.dir / "m")

    def tearDown(self):
        self.tmp.cleanup()

    def test_key_matches_dart_ingredient_key(self):
        self.assertEqual(ingredient_key("  Crni   LUK "), "crni luk")

    def test_reads_shared_foods_and_aliases_only(self):
        self.assertEqual(set(self.catalog.names), {"f1", "f2", "f3"})
        self.assertEqual(self.catalog.match("Jaja"), {"f2"})
        self.assertEqual(self.catalog.match("sir; 1"), {"f3"})
        self.assertEqual(self.catalog.match("moj luk"), set())
        self.assertEqual(self.catalog.match("kućni"), set())

    def test_ambiguous_alias_is_not_covered(self):
        report = measure(Counter({"luk": 2, "jaje": 3, "so": 1}), self.catalog)
        self.assertEqual((report.covered, report.total), (3, 6))
        self.assertEqual(report.missing, Counter({"so": 1}))
        self.assertEqual(report.ambiguous, {"luk": ["crni luk", "jaje"]})

    def test_reads_jsonl_csv_and_text(self):
        jsonl = self.dir / "t.jsonl"
        jsonl.write_text(
            json.dumps({"label": "x"}) + "\n"
            + json.dumps({"ingredients": [{"name": "Jaje"}, {"name": "so"}]}) + "\n",
            encoding="utf-8",
        )
        table = self.dir / "t.csv"
        table.write_text("name,count\njaje,4\n,2\n", encoding="utf-8")
        text = self.dir / "t.txt"
        text.write_text("jaje\n\nso\n", encoding="utf-8")
        self.assertEqual(read_names(jsonl), Counter({"jaje": 1, "so": 1}))
        self.assertEqual(read_names(table), Counter({"jaje": 4}))
        self.assertEqual(read_names(text), Counter({"jaje": 1, "so": 1}))

    def test_minimum_sets_exit_status(self):
        text = self.dir / "t.txt"
        text.write_text("jaje\nso\n", encoding="utf-8")
        args = [str(text), "--migrations", str(self.dir / "m")]
        self.assertEqual(main(args + ["--min", "50"]), 0)
        self.assertEqual(main(args + ["--min", "51"]), 1)

    def test_repository_catalog_loads(self):
        catalog = load_catalog()
        self.assertGreaterEqual(len(catalog.names), 300)
        self.assertEqual(len(catalog.match("crni luk")), 1)

    def test_eval_traces_meet_card_target(self):
        names = read_names(ROOT / "evals/capstone/traces/catalog-names-after-2.jsonl")
        self.assertGreaterEqual(measure(names, load_catalog()).percent, 90.0)


if __name__ == "__main__":
    unittest.main()
