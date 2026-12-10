# Security

This baseline protects against accidental plaintext storage and accidental inclusion of local secrets. It does not claim protection from a compromised operating system, rooted device, malicious process with equivalent privileges, or a compromised build environment.

## Public repository rules

- Never commit environment files, signing material, private keys, certificates, databases, contact exports, backups, or generated APK/AAB files.
- Do not put production credentials in tests. Integration proofs generate an ephemeral key at runtime.
- Keep personal data out of fixtures unless it is clearly synthetic and necessary for a test.
- Treat CI artifacts as build outputs, not source-controlled files.

## Release checklist

1. Run the repository secret and personal-data scan.
2. Confirm that the working tree contains no ignored sensitive files that are needed for the release.
3. Run `bash -n tool/*.sh` and the YAML lint check for `.github/workflows/ci.yml`.
4. Run host tests and the quick CI job.
5. Run the Android proof only when the release needs device-level evidence.
6. Review the generated APK outside Git history before distribution.

The database-header and plaintext checks are smoke tests. They are useful regressions but do not replace an independent cryptographic review or a recovery design review.
