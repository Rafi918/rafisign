"""RafiBoot's only package of its own: the single-sign-in seed
(rafiboot.handover, format v1), the payload it describes
(rafiboot.payload), `rafiboot update`'s app half
(rafiboot.appupdate), and `rafiboot renew` (rafiboot.renew).
Everything else in the build is upstream
siboot's own package, its own flow, its own page — see
../THIRD_PARTY_NOTICES.md and the seam list in the release notes.

RAFI · dev-rafi.me
"""

from siboot import BRANCH, REPOSITORY, VERSION
