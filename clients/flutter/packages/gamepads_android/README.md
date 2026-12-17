<!-- SPDX-License-Identifier: MPL-2.0 -->
# gamepads_android — пустая замена (TV-005)

`gamepads` нужен только на компьютере. На Android геймпад и так приходит клавишами (`gameButtonA`, стрелки), а плагин встал бы между системой и Flutter и давал бы каждое нажатие дважды. Поэтому его Android-часть заменена пустым пакетом через `dependency_overrides` приложения.
