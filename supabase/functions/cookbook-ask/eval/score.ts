// Proba pitanja nad kuvarima (kartica „Kuvari: pitanje i odgovor sa stranom“):
// probne knjige se dele na chunkove kao u obradi knjige, pretraga je kosinusna
// sličnost kao cookbook_search u bazi, a odgovor daje prava funkcija ask().
// Ovde nema mreže: embedding i model dolaze spolja (run.ts ili test).

import { chunkPage } from "../../cookbook-process/chunk.ts";
import { ask, type AskDeps, type AskResult, type Hit } from "../ask.ts";

export interface Book {
  id: string;
  title: string;
  pages: { page: number; text: string }[];
}

export interface AnswerableCase {
  id: string;
  question: string;
  book: string;
  page: number;
  facts: string[];
}

export interface UnanswerableCase {
  id: string;
  question: string;
}

export interface EvalDeps {
  embedDocuments: (texts: string[]) => Promise<number[][]>;
  embedQuery: (text: string) => Promise<number[]>;
  generate: AskDeps["generate"];
  minScore: number;
}

export interface CaseResult {
  id: string;
  question: string;
  expected: { book: string; page: number } | null;
  status: "answered" | "unknown" | "error";
  error?: string;
  answer: string;
  sources: { book: string; page: number }[];
  /** Tačna knjiga i strana su među izvorima (ili „ne znam“ kad odgovora nema). */
  pass: boolean;
  /** Izvori su samo očekivana strana, bez viška. */
  onlyExpected: boolean;
  /** Odgovor sadrži bar jednu očekivanu činjenicu. */
  factFound: boolean;
}

export interface Summary {
  answerable: number;
  answerablePass: number;
  onlyExpected: number;
  factFound: number;
  unanswerable: number;
  unanswerablePass: number;
  errors: number;
}

const USER = "00000000-0000-4000-8000-000000000000";

export function cosine(a: number[], b: number[]): number {
  if (a.length !== b.length) return 0;
  let dot = 0, left = 0, right = 0;
  for (let i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
    left += a[i] * a[i];
    right += b[i] * b[i];
  }
  return left && right ? dot / Math.sqrt(left * right) : 0;
}

interface IndexedChunk extends Hit {
  embedding: number[];
}

/** Chunkovi svih strana, istim pravilom kao cookbook-process. */
export function chunkBooks(books: Book[]): Omit<Hit, "score">[] {
  const out: Omit<Hit, "score">[] = [];
  for (const book of books) {
    for (const p of book.pages) {
      chunkPage(p.text).forEach((content, i) =>
        out.push({
          chunkId: `${book.id}:${p.page}:${i}`,
          cookbookId: book.id,
          title: book.title,
          page: p.page,
          content,
        })
      );
    }
  }
  return out;
}

export async function buildIndex(
  books: Book[],
  embedDocuments: EvalDeps["embedDocuments"],
): Promise<IndexedChunk[]> {
  const chunks = chunkBooks(books);
  const vectors = await embedDocuments(chunks.map((c) => c.content));
  if (vectors.length !== chunks.length) {
    throw new Error("embedding: broj vektora ne odgovara broju chunkova");
  }
  return chunks.map((c, i) => ({ ...c, score: 0, embedding: vectors[i] }));
}

/** Isto kao cookbook_search: sortirano po sličnosti, najviše `limit`. */
export function search(
  index: IndexedChunk[],
  embedding: number[],
  limit: number,
  bookId?: string,
): Hit[] {
  return index
    .filter((c) => !bookId || c.cookbookId === bookId)
    .map(({ embedding: e, ...c }) => ({ ...c, score: cosine(embedding, e) }))
    .sort((a, b) => b.score - a.score)
    .slice(0, limit);
}

const norm = (s: string) => s.toLowerCase().replace(/\s+/g, " ");

export function scoreCase(
  c: AnswerableCase | UnanswerableCase,
  r: AskResult,
  titleById: Map<string, string>,
): CaseResult {
  const expected = "book" in c ? { book: c.book, page: c.page } : null;
  const base = { id: c.id, question: c.question, expected };
  if (!r.ok) {
    return {
      ...base,
      status: "error",
      error: r.error,
      answer: "",
      sources: [],
      pass: false,
      onlyExpected: false,
      factFound: false,
    };
  }
  const sources = r.sources.map((s) => ({
    book: titleById.get(s.bookId) ?? s.title,
    page: s.page,
  }));
  if (!expected) {
    const pass = r.status === "unknown" && sources.length === 0;
    return {
      ...base,
      status: r.status,
      answer: r.content,
      sources,
      pass,
      onlyExpected: pass,
      factFound: pass,
    };
  }
  const hits = sources.filter((s) =>
    s.book === expected.book && s.page === expected.page
  );
  const pass = r.status === "answered" && hits.length > 0;
  const answer = norm(r.content);
  return {
    ...base,
    status: r.status,
    answer: r.content,
    sources,
    pass,
    onlyExpected: pass && hits.length === sources.length,
    factFound: r.status === "answered" &&
      (c as AnswerableCase).facts.some((f) => answer.includes(norm(f))),
  };
}

export function summarize(results: CaseResult[]): Summary {
  const a = results.filter((r) => r.expected);
  const u = results.filter((r) => !r.expected);
  return {
    answerable: a.length,
    answerablePass: a.filter((r) => r.pass).length,
    onlyExpected: a.filter((r) => r.onlyExpected).length,
    factFound: a.filter((r) => r.factFound).length,
    unanswerable: u.length,
    unanswerablePass: u.filter((r) => r.pass).length,
    errors: results.filter((r) => r.status === "error").length,
  };
}

/** Pokreće sva pitanja redom kroz pravu ask() funkciju. */
export async function runEval(
  deps: EvalDeps,
  books: Book[],
  cases: (AnswerableCase | UnanswerableCase)[],
  onResult?: (r: CaseResult) => void,
): Promise<{ results: CaseResult[]; summary: Summary }> {
  const index = await buildIndex(books, deps.embedDocuments);
  const titleById = new Map(books.map((b) => [b.id, b.title]));
  const askDeps: AskDeps = {
    reserve: () => Promise.resolve({ id: "eval" }),
    release: () => Promise.resolve(),
    embedQuery: deps.embedQuery,
    search: (_user, embedding, limit, bookId) =>
      Promise.resolve(search(index, embedding, limit, bookId)),
    generate: deps.generate,
    minScore: deps.minScore,
  };
  const results: CaseResult[] = [];
  for (const c of cases) {
    const r = scoreCase(
      c,
      await ask(askDeps, USER, { question: c.question }),
      titleById,
    );
    results.push(r);
    onResult?.(r);
  }
  return { results, summary: summarize(results) };
}
