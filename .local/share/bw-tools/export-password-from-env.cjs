// Preload for the Bitwarden CLI (node --require): `bw export --password` only
// takes the password on the command line, where any local user can read it in
// /proc/PID/cmdline. This moves it from the environment into process.argv
// after start, so the kernel's copy of the command line never holds it.
// Used by ~/.local/bin/bw-backup-cli. Variable: BW_EXPORT_PASSWORD.
'use strict';
const pw = process.env.BW_EXPORT_PASSWORD;
delete process.env.BW_EXPORT_PASSWORD;
if (pw) process.argv.push('--password=' + pw);  // = form: a password starting with '-' stays a value
