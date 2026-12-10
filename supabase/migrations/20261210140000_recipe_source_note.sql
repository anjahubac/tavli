-- Kuvari: sačuvaj kao recept. Napomena odakle je recept, npr.
-- „Velika kuvarica, str. 31“ za recept izvučen iz odgovora nad knjigama.
-- null = nepoznato (stari recepti, stari klijenti). Postojeće RLS politike i
-- grant na public.recipes pokrivaju novu kolonu. Stari klijent kolonu ne
-- šalje, pa je upsert ne briše.
alter table public.recipes
  add column source_note text
    check (source_note is null or char_length(source_note) between 1 and 300);
