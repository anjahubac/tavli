import { assertEquals, assertRejects } from "jsr:@std/assert@1";
import { parseCurrentPriceList } from "./prices.ts";

const source = {
  sourceId: "delhaize" as const,
  retailer: "Delhaize Serbia",
  url: "https://example.com/prices.csv",
  downloadUrl: "https://example.com/prices.csv",
};

const csv = (body: string) => new TextEncoder().encode(body);

Deno.test("parses quoted semicolon CSV, Serbian decimals and current rows", async () => {
  const result = await parseCurrentPriceList(
    csv(
      "BARKOD;NAZIV_PROIZVODA;JEDINICA_MERE;NAZIV TRGOVCA – FORMATA;DATUM_CENOVNIKA;REDOVNA_CENA;VRSTA_CENOVNIKA\n" +
        '123;"Mleko; punomasno";lit;Maxi;21.11.2026;123,45;VAZECI_CENOVNIK\n' +
        "124;Stari proizvod;kg;Maxi;01.11.2026;99,00;MESECNI_PRESEK\n",
    ),
    source,
  );

  assertEquals(result.rows.length, 1);
  assertEquals(result.rows[0], {
    retailer: "Delhaize Serbia",
    retailerFormat: "Maxi",
    barcode: "123",
    productName: "Mleko; punomasno",
    measure: "lit",
    priceListType: "VAZECI_CENOVNIK",
    priceDate: "2026-11-21",
    regularPriceParas: 12345,
    rowSha256: result.rows[0].rowSha256,
  });
  assertEquals(result.sourceSha256.length, 64);
});

Deno.test("parses the published retailer header with BOM and CRLF", async () => {
  const result = await parseCurrentPriceList(
    csv(
      "\uFEFFKATEGORIJA;NAZIV KATEGORIJE;Naziv proizvoda;Robna marka;Barkod proizvoda;" +
        "Jedinica mere;Naziv trgovca – formata;Datum cenovnika;Redovna cena;" +
        "Cena po jedinici mere;Snižena cena;Datum početka sniženja;" +
        "Datum kraja sniženja;Stopa PDV;VRSTA_CENOVNIKA\r\n" +
        "1;Mleko;Mleko 2,8% 1l;Imlek;8600000000017;kom;Maxi;21.11.2026;" +
        "149,99;149,99;;;;10;VAZECI_CENOVNIK\r\n",
    ),
    source,
  );

  assertEquals(result.rows.length, 1);
  assertEquals(result.rows[0].barcode, "8600000000017");
  assertEquals(result.rows[0].productName, "Mleko 2,8% 1l");
  assertEquals(result.rows[0].retailerFormat, "Maxi");
  assertEquals(result.rows[0].regularPriceParas, 14999);
});

Deno.test("accepts DD-MM-YYYY dates and skips current rows with an empty price", async () => {
  const result = await parseCurrentPriceList(
    csv(
      "Barkod proizvoda;Naziv proizvoda;Jedinica mere;Naziv trgovca - formata;Datum cenovnika;Redovna cena;VRSTA_CENOVNIKA\n" +
        "1;Mleko 1l;kom;Maxi;11-12-2026;149,99;VAZECI_CENOVNIK\n" +
        "2;Bez cene;kom;Maxi;11-12-2026;;VAZECI_CENOVNIK\n",
    ),
    source,
  );

  assertEquals(result.rows.length, 1);
  assertEquals(result.rows[0].priceDate, "2026-12-11");
  assertEquals(result.rows[0].regularPriceParas, 14999);
});

Deno.test("rejects malformed or unrecognized schemas and guessed price formats", async () => {
  await assertRejects(
    () => parseCurrentPriceList(csv("header\nvalue\n"), source),
    Error,
    "unsupported_csv_schema",
  );
  await assertRejects(
    () =>
      parseCurrentPriceList(
        csv(
          "BARKOD;NAZIV_PROIZVODA;JEDINICA_MERE;TRGOVAC_FORMAT;DATUM_CENOVNIKA;REDOVNA_CENA;VRSTA_CENOVNIKA\n" +
            "123;Mleko;lit;Maxi;2026-11-21;12.345;VAZECI_CENOVNIK\n",
        ),
        source,
      ),
    Error,
    "invalid_regular_price",
  );
});

Deno.test("rejects incomplete quoted CSV and empty current price lists", async () => {
  await assertRejects(
    () => parseCurrentPriceList(csv('"unfinished;field'), source),
    Error,
    "unterminated_quoted_field",
  );
  await assertRejects(
    () =>
      parseCurrentPriceList(
        csv(
          "BARKOD;NAZIV_PROIZVODA;JEDINICA_MERE;TRGOVAC_FORMAT;DATUM_CENOVNIKA;REDOVNA_CENA;VRSTA_CENOVNIKA\n" +
            "123;Staro;kg;Maxi;2026-11-01;99,00;MESECNI_PRESEK\n",
        ),
        source,
      ),
    Error,
    "no_current_price_rows",
  );
});
