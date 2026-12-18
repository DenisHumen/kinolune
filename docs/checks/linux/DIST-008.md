<!-- SPDX-License-Identifier: MPL-2.0 -->
# DIST-008 — установка в QEMU с Secure Boot, TPM и 3 HDD

- Система: Linux-сервер сборки (Fedora, KVM), QEMU 10 в контейнере, OVMF `OVMF_CODE.secboot.fd`, swtpm
- Сборка: ветка `feat/DIST-008-qemu-install-ci`
- Задача: DIST-008
- Дата: 2026-12-18

## Команда

```
VM_SECURE_BOOT=1 VM_TPM=1 VM_HDDS=3 VM_SMB_PORT=22445 distro/tests/vm-install.sh
```

## Результат

`ALL CHECKS PASSED`:
- установщик видит три SATA-диска и ставит систему только на NVMe; после установки диски пустые;
- установленная система загружается с включённым Secure Boot, TPM 2.0 на месте;
- `bootc status` следит за реестром, `/health` медиасервера и `/healthz` админки отвечают;
- admin входит по SSH-ключу, `~/.ssh` с меткой `ssh_home_t`;
- `smbclient` с паролем из установщика пишет в `Users/admin`, анонимный вход в `Media` закрыт;
- `bootc upgrade --check` видит новый образ, снапшот `/var` и откат (DIST-010) проходят.

Первый прогон упал на входе admin по ключу: `~/.ssh` с меткой `default_t`. Причина — обновлённый `selinux-policy` при сборке образа вернул свои подстановки путей поверх подстановок bootc. Исправлено в `distro/Containerfile`.

## Не проверено

Job `vm-install` в GitHub Actions ещё не запускался: он идёт ночью, на main и вручную.
