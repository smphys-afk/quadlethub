// What a VPS entry's zip carries besides its own files (core/package.mjs VPS_FILES), read at build time.
import vpsPrep from '../../../core/vps-prep.sh?raw';
import redirect from '../../../core/redirect.sh?raw';
import f2bFilter from '../../../core/vps/fail2ban-pangolin-filter.conf?raw';
import f2bJail from '../../../core/vps/fail2ban-pangolin-jail.conf?raw';

export const vpsFiles: Record<string, string> = {
  'vps-prep.sh': vpsPrep,
  'redirect.sh': redirect,
  'vps/fail2ban-pangolin-filter.conf': f2bFilter,
  'vps/fail2ban-pangolin-jail.conf': f2bJail,
};
