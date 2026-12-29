# Cosign keyless signing — how this pipeline avoids managing a signing key

Traditional image signing burns time on key management: generate keypair, store private key in a secrets manager, rotate periodically, recover when someone leaks it, audit who used it. Sigstore's **keyless** flow replaces all of that with two short-lived primitives — an OIDC token and an X.509 certificate — and a public transparency log.

## The flow this workflow uses

[![How the image is signed, the four questions a verifier asks, and what a valid signature does not say](diagrams/signing.png)](diagrams/signing.svg)

1. The workflow has the `id-token: write` permission and asks GitHub for an OIDC token (issuer `token.actions.githubusercontent.com`).
2. `cosign sign --yes <image>` sends that token to Sigstore Fulcio.
3. Fulcio checks the claims in the token. It issues an X.509 certificate for about 10 minutes that ties the claims to a new key pair.
4. cosign signs the image digest with the private key and then drops the key.
5. The signature, the certificate and the claims go to Rekor, the public transparency log.
6. Rekor adds an entry to its append-only log and returns a proof that the entry is in it.
7. cosign stores the signature in the same ECR repository. In the recorded run it has its own tag, `sha256-<image digest>.sig`.
8. A verifier runs `cosign verify <image> --certificate-identity-regexp ...`. It fetches the signature and certificate, checks the log entry, checks that the certificate comes from Fulcio, and compares the identity with the expected pattern.

## What's in the cert (the load-bearing assertion)

When `cosign verify` runs, it doesn't ask "do you have *a* valid signature." It asks "is the signature on this image bound to a Fulcio cert whose embedded OIDC claims match what I expect?" In this project the expected claims are:

- `iss = https://token.actions.githubusercontent.com` (only GitHub Actions issued this)
- Subject (SAN URI) matches `https://github.com/JadenRazo/aws-supply-chain-security/.github/workflows/supply-chain.yml@<ref>` — only this specific workflow file in this specific repo, on any branch or tag

A signature from any other repo, any other workflow, any other identity provider fails verification. There is no shared signing key to leak, no key rotation, no offline storage.

## Why this is better than managed PKI

| Concern | Managed PKI (e.g. KMS-backed signing key) | Keyless (Sigstore) |
|---|---|---|
| Key compromise | Long-lived secret; rotation is operationally painful | Each cert lives ~10 min; rotation is automatic |
| Audit trail | Wherever you log signing events (often inconsistent) | Public Rekor log; tamper-evident; queryable |
| Identity binding | "Some service held the key" — weak | "This specific workflow run on this commit" — strong |
| Cost | KMS key + ops overhead | $0 |

## What it doesn't solve

- **Repo compromise** — if an attacker pushes a malicious commit and triggers the workflow, the resulting signature is genuinely valid (cert claims match). Defense-in-depth here is branch protection, required reviews, and CODEOWNERS.
- **Sigstore trust root rotation** — Fulcio + Rekor have a root of trust that's expected to rotate. `cosign` handles this transparently via TUF, but air-gapped verifiers need to update their trust bundle.
- **Offline verification** — pulling Rekor entries requires network access to `rekor.sigstore.dev`. Air-gapped verification is possible with the `--offline` flag once you have a local copy of the Rekor entry, but it's not the default flow.

## Reference

- Sigstore: <https://docs.sigstore.dev/>
- Cosign keyless signing: <https://docs.sigstore.dev/cosign/signing/overview/>
- Fulcio: <https://docs.sigstore.dev/fulcio/overview/>
- Rekor: <https://docs.sigstore.dev/rekor/overview/>
- GitHub OIDC trust: <https://docs.github.com/en/actions/deployment/security-hardening-your-deployments/about-security-hardening-with-openid-connect>
