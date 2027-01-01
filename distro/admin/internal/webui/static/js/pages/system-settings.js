// SPDX-License-Identifier: MPL-2.0
// The tab Settings of the system: its name and clock, the power supply, the settings in a file, help, begin again.

import { t } from '../ui.js';
import { filePanels, saveFile, supportFile } from './system-file.js';
import { machinePanel, rename } from './system-machine.js';
import { upsPanel } from './system-ups.js';

/** The tab: settings(body, ctx). */
export function settings(body, ctx) {
  body.append(machinePanel(ctx), upsPanel(ctx), ...filePanels(ctx));
}

/** What can be done with the system and with the server; server-power.js puts them before "Restart". */
export const systemActions = () => [[
  { id: 'notify-setup', label: t('sact.notify'), hint: t('sact.notify_hint'), icon: 'notification', href: '#/services/notices' },
  { id: 'settings-save', label: t('sfile.save'), hint: t('sact.save_hint'), icon: 'download', run: saveFile },
  { id: 'support', label: t('sfile.support_get'), hint: t('sact.support_hint'), icon: 'info', run: supportFile },
]];
export const serverActions = () => [[{ id: 'rename', label: t('mach.rename_title'), hint: t('mach.address_short'), icon: 'edit', run: rename }]];
