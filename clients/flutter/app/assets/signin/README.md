<!-- SPDX-License-Identifier: MPL-2.0 -->

# Знаки Google и Apple для кнопок входа

Здесь лежат **только официальные файлы** двух компаний. Рисовать знак самим,
перекрашивать, брать из шрифтов иконок или «похожих» наборов нельзя: это
прямой запрет обеих. Пока файла нет, кнопка показывает одни слова.

| Файл | Откуда взять | Условия |
|---|---|---|
| `google-g.svg` | цветной знак «G» из `signin-assets.zip` на странице <https://developers.google.com/identity/branding-guidelines>, без изменений | товарный знак Google LLC; разрешён только в кнопке входа по этим правилам |
| `apple-logo-black.svg` | **чёрный** логотип из набора «Sign in with Apple», Apple Design Resources: <https://developer.apple.com/design/resources/>, без обрезки: поля внутри файла — его часть. Стоит на белой кнопке | товарный знак Apple Inc.; только в кнопке «Войти через Apple» по [HIG](https://developer.apple.com/design/human-interface-guidelines/sign-in-with-apple) и соглашению Apple |
| `apple-logo-white.svg` | **белый** логотип из того же набора. Стоит на тёмной капсуле, пока «Войти через Apple» — «Скоро»: чёрный на тёмном Apple не разрешает | товарный знак Apple Inc.; только в кнопке «Войти через Apple» по [HIG](https://developer.apple.com/design/human-interface-guidelines/sign-in-with-apple) и соглашению Apple |

Файлы вносят и в `design/LICENSES.md` со ссылками на правила, и в `brand_allowed`:
иначе CI их не пропустит.

Знаки **не** покрываются MPL-2.0. Кнопка (`lib/account/sign_in_button.dart`)
находит файлы сама и ставит их по правилам: «G» — с полями 12 и 10 (16 и 12 на
iOS), логотип Apple — во всю высоту кнопки, без окраски и прозрачности. Пока
файлов нет, место под них проверяют серые прямоугольники в
`test/sign_in_page_test.dart`. Положив файлы, перерисуйте снимки и посмотрите на
них: с настоящими знаками страницу ещё никто не видел.
