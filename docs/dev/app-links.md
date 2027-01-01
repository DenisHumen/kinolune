<!-- SPDX-License-Identifier: MPL-2.0 -->

# Страницы, на которые ведёт тур «Фильмы на другом компьютере?»

Приложение открывает эти адреса из тура UI-058 и показывает их QR-кодом на телевизоре. Список нужен проверкам: CI (`hygiene.yml`) смотрит, что страницы существуют, а `clients/flutter/app/test/server_tour_links_test.dart` — что в приложении те же адреса. Меняете адрес в `branding.dart` — поменяйте и здесь.

- Команда сервера: <https://kinolune.com/ru/download/server/>, <https://kinolune.com/en/download/server/>, <https://kinolune.com/uk/download/server/>
- Kinolune OS: <https://kinolune.com/ru/download/os/>, <https://kinolune.com/en/download/os/>, <https://kinolune.com/uk/download/os/>
- Руководство «Свой сервер», раздел про Windows, Mac и NAS: <https://github.com/DenisHumen/kinolune/blob/main/docs/user/ru/13-server.md>, <https://github.com/DenisHumen/kinolune/blob/main/docs/user/en/13-server.md>, <https://github.com/DenisHumen/kinolune/blob/main/docs/user/uk/13-server.md>
- Установщик: <https://kinolune.com/install.sh>
