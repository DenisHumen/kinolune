<!-- SPDX-License-Identifier: MPL-2.0 -->
# META-038

- 2026-12-15, PR #904: первая самопроверка — файлы разных сезонов скана на одной серии уходят «На проверку» (`signals.season_collision`); `Catalog::check_layout`.
- 2026-12-15, PR #914: вторая — файл на серии, которой нет у провайдера (нет `canonical_ref`), при том что провайдер знает другие серии работы (серия сверх размера сезона TMDB, сезон, которого нет на TMDB), уходит «На проверку» (`signals.beyond_provider` = `SxEy`). Тест `railgun_seasons.rs::a_file_past_the_providers_episodes_goes_to_review`.
- Осталось: решение по папке-релизу целиком; показ причин в карточке «На проверку»; замер `pa-eval`.
