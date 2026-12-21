import type { PortalAccountRole } from './portalAccess'

const REMOTE_ALLOWED = new Set(['startup', 'start', 'restart', 'start-vm', 'reboot', 'apply-inis'])

export function canAccessCommand(
  commandName: string,
  localViewer: boolean,
  role: PortalAccountRole,
  nextGen = false,
) {
  if (role === 'player') return false
  if (localViewer) return true
  if (role === 'admin') return false
  return REMOTE_ALLOWED.has(commandName) ||
    (role === 'owner' && (['stop', 'update', 'update-with-tanks'].includes(commandName) ||
      (nextGen && ['backup', 'import'].includes(commandName))))
}
