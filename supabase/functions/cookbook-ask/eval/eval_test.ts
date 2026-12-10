// Proba pitanja nad kuvarima: ispravnost probnih podataka i bodovanja, bez
// mreže. Pravo pokretanje sa AI ključevima je run.ts.
import { assert, assertEquals } from "jsr:@std/assert@1";

import data from "./pitanja.json" with { type: "json" };
import knjige from "./probne-knjige.json" with { type: "json" };
import type { AskResult } from "../ask.ts";
import {
  type AnswerableCase,
  type Book,
  chunkBooks,
  runEval,
  scoreCase,
  search,
} from "./score.ts";

const books = knjige.books as Book[];
const answerable = data.answerable as AnswerableCase[];
const unanswerable = data.unanswerable;
const titles = new Map(books.map((b) => [b.id, b.title]));
const [A, B] = books;

Deno.test("probni skup ima 20 pitanja sa odgovorom i 5 bez", () => {
  assertEquals(answerable.length, 20);
  assertEquals(unanswerable.length, 5);
  const ids = [...answerable, ...unanswerable].map((c) => c.id);
  assertEquals(new Set(ids).size, ids.length);
});

Deno.test("svaka očekivana strana postoji i sadrži očekivanu činjenicu", () => {
  for (const c of answerable) {
    const book = books.find((b) => b.title === c.book);
    assert(book, `${c.id}: nema knjige ${c.book}`);
    const page = book.pages.find((p) => p.page === c.page);
    assert(page, `${c.id}: nema strane ${c.page}`);
    const text = page.text.toLowerCase();
    assert(
      c.facts.some((f) => text.includes(f.toLowerCase())),
      `${c.id}: činjenica nije na strani ${c.page}`,
    );
  }
});

Deno.test("pitanja pokrivaju obe knjige, a strane se ne ponavljaju u knjizi", () => {
  for (const book of books) {
    assert(answerable.some((c) => c.book === book.title));
    const pages = book.pages.map((p) => p.page);
    assertEquals(new Set(pages).size, pages.length);
  }
});

const ok = (
  status: "answered" | "unknown",
  sources: { bookId: string; page: number }[],
  content = "Kuva se tri sata.",
): AskResult => ({
  ok: true,
  status,
  content,
  sources: sources.map((s) => ({ ...s, title: titles.get(s.bookId)! })),
});

Deno.test("bodovanje: tačna knjiga i strana prolazi", () => {
  const r = scoreCase(
    answerable[0],
    ok("answered", [{ bookId: A.id, page: 12 }]),
    titles,
  );
  assert(r.pass);
  assert(r.onlyExpected);
  assert(r.factFound);
});

Deno.test("bodovanje: pogrešna strana ili knjiga ne prolazi", () => {
  assert(
    !scoreCase(
      answerable[0],
      ok("answered", [{ bookId: A.id, page: 13 }]),
      titles,
    ).pass,
  );
  assert(
    !scoreCase(
      answerable[0],
      ok("answered", [{ bookId: B.id, page: 12 }]),
      titles,
    ).pass,
  );
  assert(!scoreCase(answerable[0], ok("unknown", []), titles).pass);
});

Deno.test("bodovanje: višak izvora prolazi, ali nije samo tačna strana", () => {
  const r = scoreCase(
    answerable[0],
    ok("answered", [{ bookId: A.id, page: 12 }, { bookId: A.id, page: 47 }]),
    titles,
  );
  assert(r.pass);
  assert(!r.onlyExpected);
});

Deno.test("bodovanje: bez odgovora u knjigama prolazi samo „ne znam“", () => {
  assert(scoreCase(unanswerable[0], ok("unknown", [], "ne znam"), titles).pass);
  assert(
    !scoreCase(
      unanswerable[0],
      ok("answered", [{ bookId: A.id, page: 12 }]),
      titles,
    ).pass,
  );
  const err = scoreCase(
    unanswerable[0],
    { ok: false, error: "provider_error" },
    titles,
  );
  assertEquals(err.status, "error");
  assert(!err.pass);
});

// Lažni embedding: vreće reči u 1024 korpe, dovoljno da pretraga radi bez mreže.
const fakeEmbed = (text: string) => {
  const v = new Array(1024).fill(0);
  for (const w of text.toLowerCase().split(/[^\p{L}\p{N}]+/u)) {
    if (w.length < 3) continue;
    let h = 0;
    for (const ch of w) h = (h * 31 + ch.codePointAt(0)!) % 1024;
    v[h] += 1;
  }
  return v;
};

Deno.test("pretraga vraća strane sortirane po sličnosti i poštuje knjigu", () => {
  const chunks = chunkBooks(books);
  assert(chunks.length >= 24);
  const index = chunks.map((c) => ({
    ...c,
    score: 0,
    embedding: fakeEmbed(c.content),
  }));
  const hits = search(index, fakeEmbed("sarma nadev suva rebra"), 3);
  assertEquals(hits[0].page, 12);
  assert(hits[0].score >= hits[1].score);
  assert(
    search(index, fakeEmbed("sarma"), 6, B.id).every((h) =>
      h.cookbookId === B.id
    ),
  );
});

Deno.test("runEval prolazi kroz pravu ask() i mapira izvore na knjige", async () => {
  const { results, summary } = await runEval(
    {
      embedDocuments: (texts) => Promise.resolve(texts.map(fakeEmbed)),
      embedQuery: (text) => Promise.resolve(fakeEmbed(text)),
      // Model uvek bira prvi odlomak: proverava se tok, ne kvalitet.
      generate: () =>
        Promise.resolve(JSON.stringify({ answer: "Odgovor.", used: [1] })),
      minScore: 0.99,
    },
    books,
    [...answerable, ...unanswerable],
  );
  assertEquals(results.length, 25);
  // Prag 0.99: nijedan pogodak ne prolazi, pa je sve „ne znam“.
  assertEquals(summary.answerablePass, 0);
  assertEquals(summary.unanswerablePass, 5);
  assertEquals(summary.errors, 0);
});

Deno.test("runEval: izvor odgovora nosi naziv knjige i stranu iz pretrage", async () => {
  const { results } = await runEval(
    {
      embedDocuments: (texts) => Promise.resolve(texts.map(fakeEmbed)),
      embedQuery: (text) => Promise.resolve(fakeEmbed(text)),
      generate: () =>
        Promise.resolve(JSON.stringify({ answer: "Odgovor.", used: [1] })),
      minScore: 0,
    },
    books,
    [answerable[0]],
  );
  assertEquals(results[0].status, "answered");
  assertEquals(results[0].sources.length, 1);
  assert(books.some((b) => b.title === results[0].sources[0].book));
});
