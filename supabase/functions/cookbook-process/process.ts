// Obrada jedne knjige u koracima koji mogu da se nastave (spec 026, FR-002):
// preuzmi fajl, izvuci tekst po stranici, podeli na chunkove, ugradi i upiši.
// Stranice se ugrađuju u grupama (do 100 chunkova po pozivu); posle svake
// grupe `next_page` napreduje, a upis chunkova je idempotentan,
// pa ponovljen ili prekinut poziv ne pravi duplikate. Ne loguje sadržaj knjige.

import { chunkPage } from "./chunk.ts";
import { EMBEDDING_DIMENSIONS, EmbedQuotaError } from "./embed.ts";
import { ExtractError } from "./extract.ts";

export { EMBEDDING_DIMENSIONS };
export const MAX_FILE_BYTES = 15 * 1024 * 1024;
/** Jedna stranica sa više chunkova od ovoga je neispravna knjiga, ne posao za embedding. */
export const MAX_CHUNKS_PER_PAGE = 200;
/** Margina ispod limita Edge Function-a; posle nje poziv vraća `partial`. */
export const DEFAULT_BUDGET_MS = 100_000;
/** Najviše chunkova u jednom embedding pozivu (granica batchEmbedContents). */
export const EMBED_BATCH_CHUNKS = 100;

export interface Book {
  id: string;
  householdId: string;
  storagePath: string;
  filename: string;
  embeddingModel: string;
  status: "uploaded" | "processing" | "ready" | "failed";
  nextPage: number;
  pages: number | null;
  errorCode?: string | null;
}

export interface ChunkRow {
  cookbookId: string;
  householdId: string;
  page: number;
  chunkIndex: number;
  content: string;
  embedding: number[];
}

export interface ProcessDeps {
  getBook: (id: string) => Promise<Book | null>;
  /** Atomski preuzima obradu; false kad je već radi drugi poziv. */
  claim: (id: string, embeddingModel: string) => Promise<boolean>;
  unclaim: (id: string) => Promise<void>;
  download: (storagePath: string) => Promise<Uint8Array>;
  /** Tekst po stranici; baca ExtractError za no_text, corrupt, too_many_pages. */
  extract: (filename: string, bytes: Uint8Array) => Promise<string[]>;
  embed: (texts: string[], userId?: string) => Promise<number[][]>;
  embeddingModel: string;
  /** Upis koji preskače već postojeće (knjiga, stranica, indeks). */
  insertChunks: (rows: ChunkRow[]) => Promise<void>;
  updateBook: (id: string, patch: Partial<Book>) => Promise<void>;
  now: () => number;
}

export interface ProcessResult {
  status: "ready" | "failed" | "partial" | "busy";
  nextPage: number;
}

export async function processBook(
  deps: ProcessDeps,
  bookId: string,
  options: { budgetMs?: number; userId?: string; batchChunks?: number } = {},
): Promise<ProcessResult> {
  const budgetMs = options.budgetMs ?? DEFAULT_BUDGET_MS;
  const batchChunks = Math.max(1, options.batchChunks ?? EMBED_BATCH_CHUNKS);
  const initial = await deps.getBook(bookId);
  if (!initial) return { status: "failed", nextPage: 1 };
  if (
    initial.status === "ready" && initial.embeddingModel === deps.embeddingModel
  ) {
    return { status: "ready", nextPage: initial.nextPage };
  }
  if (
    initial.status === "failed" &&
    initial.embeddingModel === deps.embeddingModel
  ) {
    return { status: "failed", nextPage: initial.nextPage };
  }

  if (!(await deps.claim(initial.id, deps.embeddingModel))) {
    return { status: "busy", nextPage: initial.nextPage };
  }
  try {
    const book = await deps.getBook(bookId);
    if (!book) return { status: "failed", nextPage: 1 };
    const fail = async (code: string): Promise<ProcessResult> => {
      await deps.updateBook(book.id, { status: "failed", errorCode: code });
      return { status: "failed", nextPage: book.nextPage };
    };
    if (!/\.(pdf|epub)$/i.test(book.filename)) return fail("unsupported_type");
    const started = deps.now();
    await deps.updateBook(book.id, { status: "processing" });

    const bytes = await deps.download(book.storagePath);
    if (bytes.byteLength > MAX_FILE_BYTES) return fail("too_large");

    let pages: string[];
    try {
      pages = await deps.extract(book.filename, bytes);
    } catch (e) {
      return fail(e instanceof ExtractError ? e.code : "extract_failed");
    }
    await deps.updateBook(book.id, { pages: pages.length });

    const firstPage = book.nextPage;
    let n = firstPage;
    while (n <= pages.length) {
      // Bar jedna grupa po pozivu, da obrada uvek napreduje.
      if (n > firstPage && deps.now() - started > budgetMs) {
        return { status: "partial", nextPage: n };
      }
      // Grupa susednih stranica čiji chunkovi staju u jedan embedding poziv:
      // svaki poziv troši jednu AI rezervaciju, pa jedan poziv po stranici
      // potroši dnevni limit korisnika već na srednjoj knjizi.
      const group: { page: number; chunks: string[] }[] = [];
      let total = 0;
      for (let p = n; p <= pages.length; p++) {
        const chunks = chunkPage(pages[p - 1]);
        if (chunks.length > MAX_CHUNKS_PER_PAGE) {
          if (group.length === 0) return fail("too_large");
          break;
        }
        if (group.length > 0 && total + chunks.length > batchChunks) break;
        group.push({ page: p, chunks });
        total += chunks.length;
      }
      const texts = group.flatMap((g) => g.chunks);
      if (texts.length > 0) {
        let vectors: number[][];
        try {
          vectors = await deps.embed(texts, options.userId);
        } catch (error) {
          if (error instanceof EmbedQuotaError) {
            await deps.updateBook(book.id, {
              status: "processing",
              errorCode: "quota_exceeded",
            });
            throw error;
          }
          await deps.updateBook(book.id, {
            status: "processing",
            errorCode: "embed_failed",
          });
          return { status: "partial", nextPage: n };
        }
        if (
          vectors.length !== texts.length ||
          vectors.some((v) => v.length !== EMBEDDING_DIMENSIONS)
        ) {
          return fail("embed_invalid");
        }
        let k = 0;
        const rows: ChunkRow[] = [];
        for (const g of group) {
          g.chunks.forEach((content, i) => {
            rows.push({
              cookbookId: book.id,
              householdId: book.householdId,
              page: g.page,
              chunkIndex: i,
              content,
              embedding: vectors[k++],
            });
          });
        }
        await deps.insertChunks(rows);
      }
      n = group[group.length - 1].page + 1;
      await deps.updateBook(book.id, { nextPage: n });
    }

    await deps.updateBook(book.id, {
      status: "ready",
      nextPage: pages.length + 1,
      errorCode: null,
    });
    return { status: "ready", nextPage: pages.length + 1 };
  } finally {
    await deps.unclaim(initial.id).catch(() => {});
  }
}
