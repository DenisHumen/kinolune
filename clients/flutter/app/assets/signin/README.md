<!-- SPDX-License-Identifier: MPL-2.0 -->

# Знаки Google и Apple для кнопок входа

Здесь лежат **только официальные файлы** двух компаний. Рисовать знак самим,
перекрашивать, брать из шрифтов иконок или «похожих» наборов нельзя: это
прямой запрет обеих. Пока файла нет, кнопка показывает одни слова.

| Файл | Откуда взять | Условия |
|---|---|---|
| `google-g.svg` | цветной знак «G» из `signin-assets.zip` на странице <https://developers.google.com/identity/branding-guidelines>, без изменений | товарный знак Google LLC; разрешён только в кнопке входа по этим правилам |
| `apple-logo.svg` | чёрный логотип «Logo and text» из Apple Design Resources: <https://developer.apple.com/design/resources/> (Sign in with Apple), без обрезки | товарный знак Apple Inc.; только в кнопке «Войти через Apple» по [HIG](https://developer.apple.com/design/human-interface-guidelines/sign-in-with-apple) и соглашению Apple |

Файлы вносят и в `design/LICENSES.md` со ссылками на правила, и в `brand_allowed`:
иначе CI их не пропустит.

Знаки **не** покрываются MPL-2.0. Кнопка (`lib/account/sign_in_button.dart`)
находит файлы сама, код менять не нужно.
