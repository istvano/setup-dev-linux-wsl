# identity check never asks for a passphrase — short design

Date: 2026-11-30. Approved by the operator in conversation. Closes the L3 follow-up in
`TASKS.md` ("script/verify prompts for the SSH key's passphrase").

**Why.** `script/identity` (run by verify) signs a test commit with the SSH signing key.
A passphrase-protected key that no ssh-agent holds makes `ssh-keygen -Y sign` prompt.
From setup-dev-win's `verify.ps1` the Linux output is captured and indented, so the prompt
is invisible: verify hangs, then fails with "incorrect passphrase" (seen 2026-11-30). The
GitHub check, which uses `BatchMode=yes`, then warns "key not enrolled" for the same
reason, which is misleading.

**Approaches.** (A, chosen) detect a locked key before signing and report `not checked:`;
(B) document `ssh-add` before verify — rejected, it leaves verify able to hang;
(C) run signing with stdin from /dev/null — rejected, `ssh-keygen` reads the passphrase
from the TTY, and a failure would still read as a signing defect.

**Design.**
- Before the signing step, `script/identity` decides whether the signing key is usable
  without a prompt: the private key file is the `user.signingkey` path without `.pub`;
  it is *locked* when `ssh-keygen -y -P '' -f <private>` fails, and *held* when the
  public key's fingerprint (`ssh-keygen -lf <pub>`, field 2) appears in `ssh-add -l`.
  A `key::` literal signing key is treated as agent-only: usable only when held.
- Locked and not held: print `not checked: commit signing (the key has a passphrase and no
  ssh-agent holds it; run ssh-add, then verify again)` and count no failure; the commit is
  never attempted. The GitHub check likewise prints `not checked: GitHub authentication
  (the key has a passphrase and no ssh-agent holds it)` instead of the enrol warning.
- "Locked" means only that `ssh-keygen -y -P ''` reported `incorrect passphrase`; a corrupt or
  unreadable key is treated as usable so signing runs and fails with the real error. A `key::`
  literal, or a `.pub` with no private file beside it, is agent-only and prints `not checked:
  commit signing (the key is only in an ssh-agent and no agent holds it; run ssh-add, then
  verify again)` when no agent holds it.
- Unlocked, or held by an agent: both checks run exactly as today; a real signing failure
  still fails.
- `not checked:` lines start at column 0 so verify's `check()` shows them under [OK].
- `script/identity` never prompts in any path (it is check-only; key creation is the
  chezmoi `run_after_12_ssh-key` hook, unchanged).

**Records.** OPERATIONS ("Enrol this machine's SSH key"): the note and `ssh-add`. TASKS:
close the follow-up; record L5 acceptance (2026-11-30: `claude mcp add probe -- npx -y
left-pad@1.3.0` refused "not allowed by enterprise policy"; verify reports the Windows
policy in place).
