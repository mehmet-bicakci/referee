# Security policy

No independent penetration test or anonymity certification has been completed. Read [Privacy and double-blind reviews](PRIVACY.md) before handling confidential work.

## Reporting a vulnerability

Use GitHub's **Security → Report a vulnerability** if available. Otherwise contact the repository owner privately through an established channel and request a secure reporting route. Avoid public issues, comments and pull requests for vulnerabilities. Do not attach real papers, review text, private keys, provider responses, screenshots of real assignments or archive files.

Include the revision, operating system, affected feature, observed impact, a minimal reproduction with invented data and any safe workaround. Report a suspected disclosure to the appropriate editor or institutional contact through approved channels. Preserve evidence privately and revoke exposed credentials when applicable.

## Protection boundaries

- Native drafts use AES-256-CBC with random IVs and HMAC-SHA-256 over a domain separator, the review identifier and the encrypted payload. Encryption and authentication use distinct keys. Native backups use a separate domain and PBKDF2-HMAC-SHA-256 with 600,000 iterations and a random salt. Browser backups use AES-256-GCM and PBKDF2-HMAC-SHA-256 with 600,000 iterations. The formats are separate.
- A draft authentication failure blocks saving. A writable archive, compromised account, malicious local service or modified software is outside the trusted boundary. Encryption does not prevent deletion, replay of an old file or access while the app is unlocked.
- Run the indexer and optional login agent from trusted software outside the archive. Keep the runtime and system PDF tools under your control. The agent runs as your account. An explicit PDF helper is executable code. Do not select one supplied by a manuscript author.
- The Mac app is built and signed locally. Review source and checksums before building. Use fictional material to validate permission prompts, recovery, both report audiences and any AI connection. Do not treat a successful build or an enabled connection as approval to process confidential data.

## Maintainer checks

Treat cross-audience leakage, accidental disclosure, unsafe code execution and draft loss as release blockers. Record the affected versions, regression test and mitigation privately before coordinating disclosure.
