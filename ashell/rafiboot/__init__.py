"""RafiBoot for a-Shell: installs RafiSign onto the iPhone it runs on,
signed with the student's own Apple Account, with no computer.

RafiBoot's own top half (Arabic-first, single-purpose: one payload,
RafiSign) on the vendored engine in the `siboot` package beside this
one — BariStore's a-Shell engine (MIT), as vendored by FrizzleM/siboot
2.0.0; see ../THIRD_PARTY_NOTICES.md. The engine is never edited here;
this package decides the order, the words, and what is handed over.

رافي رعد — DEV RAFI · dev-rafi.me
"""

VERSION = "1.0.0"

# Where rafiboot is published: install.sh and `rafiboot update` read
# ashell/install.sh and ashell/bin/rafiboot.zip from this branch.
REPOSITORY = "Rafi918/rafisign"
BRANCH = "main"
