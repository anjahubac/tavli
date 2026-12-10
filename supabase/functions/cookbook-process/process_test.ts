// 026 / Task 3: obrada knjige u koracima koji mogu da se nastave, sa lažnim
// zavisnostima (bez mreže, baze i pravog PDF-a).
import { assert, assertEquals } from "jsr:@std/assert@1";

import { ExtractError } from "./extract.ts";
import { EmbedQuotaError } from "./embed.ts";
import {
  type Book,
  type ChunkRow,
  EMBEDDING_DIMENSIONS,
  MAX_CHUNKS_PER_PAGE,
  MAX_FILE_BYTES,
  processBook,
  type ProcessDeps,
} from "./process.ts";

const HH = "11111111-1111-4111-8111-111111111111";

function vec(): number[] {
  return new Array(EMBEDDING_DIMENSIONS).fill(0.01);
}

function fixture(opts: {
  pages?: string[];
  filename?: string;
  bytes?: number;
  extractError?: ExtractError;
  embedFailAtCall?: number;
  embedDims?: number;
  clockStep?: number;
  claim?: boolean;
  book?: Partial<Book>;
} = {}) {
  const book: Book = {
    id: "b1",
    householdId: HH,
    storagePath: `${HH}/knjiga.pdf`,
    filename: opts.filename ?? "knjiga.pdf",
    embeddingModel: "gemini-embedding-001",
    status: "uploaded",
    nextPage: 1,
    pages: null,
    ...opts.book,
  };
  const rows: ChunkRow[] = [];
  const patches: Record<string, unknown>[] = [];
  let embedCalls = 0, downloads = 0, t = 0;
  const claims = { claim: 0, unclaim: 0, allow: opts.claim ?? true };
  const deps: ProcessDeps = {
    getBook: async () => book,
    claim: async (_id, model) => {
      claims.claim++;
      if (model !== "gemini-embedding-001") throw new Error("wrong model");
      if (book.embeddingModel !== model) {
        rows.length = 0;
        Object.assign(book, {
          embeddingModel: model,
          nextPage: 1,
          pages: null,
          status: "processing",
        });
      }
      return claims.allow;
    },
    unclaim: async () => {
      claims.unclaim++;
    },
    download: async () => {
      downloads++;
      return new Uint8Array(opts.bytes ?? 100);
    },
    extract: async () => {
      if (opts.extractError) throw opts.extractError;
      return opts.pages ??
        ["Prva strana o sarmi.", "Druga strana o pasulju.", "Treca strana."];
    },
    embed: async (texts) => {
      embedCalls++;
      if (opts.embedFailAtCall === embedCalls) throw new Error("provider down");
      const dims = opts.embedDims ?? EMBEDDING_DIMENSIONS;
      return texts.map(() => new Array(dims).fill(0.01));
    },
    embeddingModel: "gemini-embedding-001",
    insertChunks: async (r) => {
      for (const row of r) {
        // idempotentno: isti (knjiga, stranica, indeks) se ne upisuje dvaput
        const exists = rows.some((x) =>
          x.cookbookId === row.cookbookId && x.page === row.page &&
          x.chunkIndex === row.chunkIndex
        );
        if (!exists) rows.push(row);
      }
    },
    updateBook: async (_id, patch) => {
      patches.push(patch);
      Object.assign(book, patch);
    },
    now: () => (t += opts.clockStep ?? 0),
  };
  return {
    deps,
    book,
    rows,
    patches,
    claims,
    calls: () => ({ embedCalls, downloads }),
  };
}

Deno.test("cela knjiga: ready, chunkovi nose stranicu i indeks, jedan embed za malu knjigu", async () => {
  const f = fixture();
  const r = await processBook(f.deps, "b1");
  assertEquals(r, { status: "ready", nextPage: 4 });
  assertEquals(f.book.status, "ready");
  assertEquals(f.book.pages, 3);
  assertEquals(f.rows.map((x) => [x.page, x.chunkIndex]), [[1, 0], [2, 0], [
    3,
    0,
  ]]);
  assert(
    f.rows.every((x) =>
      x.householdId === HH && x.embedding.length === EMBEDDING_DIMENSIONS
    ),
  );
  assertEquals(f.calls().embedCalls, 1);
});

Deno.test("knjiga od 300 strana: stranice se spajaju u pakete do 100 chunkova", async () => {
  // ~1.600 znakova po strani daje 2 chunka; 600 chunkova = 6 poziva, ne 300.
  const page = "Sastojci i priprema recepta. ".repeat(55);
  const f = fixture({ pages: new Array(300).fill(page) });
  const sizes: number[] = [];
  const embed = f.deps.embed;
  f.deps.embed = async (texts, userId) => {
    sizes.push(texts.length);
    return await embed(texts, userId);
  };
  const r = await processBook(f.deps, "b1");
  assertEquals(r, { status: "ready", nextPage: 301 });
  assertEquals(f.rows.length, 600);
  assertEquals(f.calls().embedCalls, 6);
  assert(sizes.every((n) => n <= 100));
  assertEquals(
    new Set(f.rows.map((x) => `${x.page}:${x.chunkIndex}`)).size,
    600,
  );
  assertEquals(f.rows.filter((x) => x.page === 300).length, 2);
});

Deno.test("pad paketa: nastavak kreće od prve strane tog paketa, bez duplikata", async () => {
  const page = "Sastojci i priprema recepta. ".repeat(55);
  const f = fixture({ pages: new Array(120).fill(page), embedFailAtCall: 2 });
  const first = await processBook(f.deps, "b1");
  assertEquals(first, { status: "partial", nextPage: 51 });
  assertEquals(f.rows.length, 100);
  const second = await processBook(f.deps, "b1");
  assertEquals(second, { status: "ready", nextPage: 121 });
  assertEquals(f.rows.length, 240);
});

Deno.test("promenjen embedding model briše stare chunkove i obrađuje knjigu ponovo", async () => {
  const f = fixture({
    book: {
      status: "ready",
      embeddingModel: "old-model",
      nextPage: 4,
      pages: 3,
    },
  });
  const r = await processBook(f.deps, "b1");
  assertEquals(r, { status: "ready", nextPage: 4 });
  assertEquals(f.book.embeddingModel, "gemini-embedding-001");
  assertEquals(f.book.pages, 3);
  assertEquals(f.calls().embedCalls, 1);
});

Deno.test("prekid usred obrade: partial, upisano ostaje, nastavak ne duplira", async () => {
  const f = fixture({ embedFailAtCall: 2 });
  const first = await processBook(f.deps, "b1", { batchChunks: 1 });
  assertEquals(first, { status: "partial", nextPage: 2 });
  assertEquals(f.book.status, "processing");
  assertEquals(f.book.errorCode, "embed_failed");
  assertEquals(f.rows.length, 1);

  const second = await processBook(f.deps, "b1", { batchChunks: 1 });
  assertEquals(second, { status: "ready", nextPage: 4 });
  assertEquals(f.rows.length, 3);
  assertEquals(new Set(f.rows.map((x) => `${x.page}:${x.chunkIndex}`)).size, 3);
  assertEquals(f.book.errorCode ?? null, null);
  // strana 1 se nije ponovo ugrađivala: 1 (uspeh) + 1 (pad) + 2 (nastavak)
  assertEquals(f.calls().embedCalls, 4);
});

Deno.test("knjiga bez teksta: failed no_text, nijedan chunk", async () => {
  const f = fixture({ extractError: new ExtractError("no_text") });
  assertEquals(await processBook(f.deps, "b1"), {
    status: "failed",
    nextPage: 1,
  });
  assertEquals(f.book.status, "failed");
  assertEquals(f.book.errorCode, "no_text");
  assertEquals(f.rows.length, 0);
});

Deno.test("oštećen i preobiman fajl: failed sa kodom", async () => {
  const corrupt = fixture({ extractError: new ExtractError("corrupt") });
  await processBook(corrupt.deps, "b1");
  assertEquals(corrupt.book.errorCode, "corrupt");

  const tooMany = fixture({ extractError: new ExtractError("too_many_pages") });
  await processBook(tooMany.deps, "b1");
  assertEquals(tooMany.book.errorCode, "too_many_pages");
});

Deno.test("fajl veći od granice se odbija pre izvlačenja teksta", async () => {
  const f = fixture({ bytes: MAX_FILE_BYTES + 1 });
  await processBook(f.deps, "b1");
  assertEquals(f.book.status, "failed");
  assertEquals(f.book.errorCode, "too_large");
  assertEquals(f.calls().embedCalls, 0);
});

Deno.test("potrošena kvota prekida pre provider poziva i ostavlja stranu za nastavak", async () => {
  const f = fixture({ embedFailAtCall: 1 });
  f.deps.embed = async () => {
    throw new EmbedQuotaError(60);
  };
  let threw = false;
  try {
    await processBook(f.deps, "b1", { userId: "user-1" });
  } catch (error) {
    threw = error instanceof EmbedQuotaError;
  }
  assertEquals(threw, true);
  assertEquals(f.book.nextPage, 1);
  assertEquals(f.book.errorCode, "quota_exceeded");
  assertEquals(f.claims.unclaim, 1);
  assertEquals(f.rows.length, 0);
});

Deno.test("nepodržana vrsta fajla: failed unsupported_type, bez preuzimanja", async () => {
  const f = fixture({ filename: "knjiga.docx" });
  await processBook(f.deps, "b1");
  assertEquals(f.book.errorCode, "unsupported_type");
  assertEquals(f.calls().downloads, 0);
});

Deno.test("pogrešna dimenzija vektora: failed embed_invalid, ništa se ne upisuje", async () => {
  const f = fixture({ embedDims: 12 });
  await processBook(f.deps, "b1");
  assertEquals(f.book.status, "failed");
  assertEquals(f.book.errorCode, "embed_invalid");
  assertEquals(f.rows.length, 0);
});

Deno.test("vremenski budžet: posle isteka vraća partial, sledeći poziv nastavlja", async () => {
  const f = fixture({ clockStep: 1000 });
  const first = await processBook(f.deps, "b1", {
    budgetMs: 1500,
    batchChunks: 1,
  });
  assertEquals(first.status, "partial");
  assertEquals(first.nextPage, 3);
  const second = await processBook(f.deps, "b1", { budgetMs: 1_000_000 });
  assertEquals(second.status, "ready");
  assertEquals(f.rows.length, 3);
});

Deno.test("već gotova ili nepostojeća knjiga: nema preuzimanja ni troška", async () => {
  const done = fixture({ book: { status: "ready", nextPage: 4, pages: 3 } });
  assertEquals(await processBook(done.deps, "b1"), {
    status: "ready",
    nextPage: 4,
  });
  assertEquals(done.calls().downloads, 0);

  const f = fixture();
  f.deps.getBook = async () => null;
  assertEquals((await processBook(f.deps, "nema")).status, "failed");
});

Deno.test("prazna stranica napreduje brojač bez poziva embeddinga", async () => {
  const f = fixture({ pages: ["Prva", "   ", "Treca"] });
  assertEquals(
    (await processBook(f.deps, "b1", { batchChunks: 1 })).status,
    "ready",
  );
  assertEquals(f.rows.map((x) => x.page), [1, 3]);
  assertEquals(f.calls().embedCalls, 2);
});

Deno.test("stranica sa previše chunkova: failed too_large, bez embeddinga", async () => {
  const huge = "reč ".repeat(MAX_CHUNKS_PER_PAGE * 400);
  const f = fixture({ pages: ["Prva", huge] });
  const r = await processBook(f.deps, "b1");
  assertEquals(r.status, "failed");
  assertEquals(f.book.errorCode, "too_large");
  assertEquals(f.calls().embedCalls, 1);
});

Deno.test("obradu je već preuzeo drugi poziv: busy, bez preuzimanja fajla i troška", async () => {
  const f = fixture({ claim: false });
  const r = await processBook(f.deps, "b1");
  assertEquals(r.status, "busy");
  assertEquals(f.calls().downloads, 0);
  assertEquals(f.calls().embedCalls, 0);
  assertEquals(f.patches.length, 0);
  assertEquals(f.claims.unclaim, 0);
});

Deno.test("preuzimanje se oslobađa posle uspeha, prekida i greške", async () => {
  const ok = fixture();
  await processBook(ok.deps, "b1");
  assertEquals([ok.claims.claim, ok.claims.unclaim], [1, 1]);

  const partial = fixture({ embedFailAtCall: 1 });
  assertEquals((await processBook(partial.deps, "b1")).status, "partial");
  assertEquals(partial.claims.unclaim, 1);

  const failed = fixture({ extractError: new ExtractError("no_text") });
  await processBook(failed.deps, "b1");
  assertEquals(failed.claims.unclaim, 1);
});

Deno.test("izuzetak usred obrade ne ostavlja knjigu zaključanom", async () => {
  const f = fixture();
  f.deps.insertChunks = async () => {
    throw new Error("db down");
  };
  let threw = false;
  try {
    await processBook(f.deps, "b1");
  } catch {
    threw = true;
  }
  assertEquals(threw, true);
  assertEquals(f.claims.unclaim, 1);
});
