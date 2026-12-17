The signed list of a made-up release 1.15.0, for the tests of the apps' Update button (docs/updates.md).

- `test-public.txt`: the public half of a throwaway key. Its private half was deleted once these were signed.
- `SHA256SUMS`: four made-up files and their SHA-256.
- `SHA256SUMS.sig`: its good signature (over the line `vpn-sync release`, a newline, then the file).
- `SHA256SUMS.no-prefix.sig`: a real signature by the same key over the file alone, which has to be refused.
