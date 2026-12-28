# Releasing

1. Set `src/VERSION` and add `.github/release-notes/<version>.md`.
2. Push `main`, then push the tag `v<version>`. The release workflow publishes the files.
3. When the release exists, run the "Update release notes" workflow to apply the notes. It rewrites the notes of every release that has a file.

## Signing

Releases are signed only once a key is configured. It takes a key without a passphrase, kept for this purpose, and a safe offline copy of it: installed copies will refuse releases that are not signed with it.

```bash
export GNUPGHOME="$(mktemp -d)"
gpg --batch --passphrase '' --quick-gen-key 'sleep-aur releases' ed25519 sign never
gpg --armor --export > src/release-key.asc
gpg --armor --export-secret-keys | gh secret set RELEASE_SIGNING_KEY
```

Then paste the content of `src/release-key.asc` into `RELEASE_KEY` in `installer.sh`, save the private key somewhere offline, delete the temporary `GNUPGHOME` and commit both files. The smoke tests fail if the two copies differ.
