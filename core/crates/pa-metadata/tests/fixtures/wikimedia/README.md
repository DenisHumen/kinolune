<!-- SPDX-License-Identifier: MPL-2.0 -->
# Кассета Wikidata, Википедии и Commons для тестов (META-043)

`cassette.jsonl` — HTTP-кассета для `ReplayTransport` (формат — в rustdoc `pa_metadata::replay`).

**Данные синтетические.** Структура повторяет ответы MediaWiki API (`list=search`, `wbgetentities`, `prop=extracts|info`, `prop=imageinfo`), но фильм «The Salt Road», люди, тексты и номера `Q9000xx` выдуманы. Сверка с живым API — тест `rare_titles_live` в `pa-catalog` (`--ignored`).
