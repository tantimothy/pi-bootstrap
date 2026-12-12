**What this patch is for.** It gives the agent sandbox `git lfs`, so a
`git clone` or `git pull` of a repo that uses Git Large File Storage fetches
the real files instead of leaving small pointer stubs. Stock NanoClaw's agent
image has `git` but not `git-lfs`.

**Files it changes, and where.**

| File | Anchor it splices at | What it adds |
|---|---|---|
| `container/Dockerfile` | the line `# ---- Bun runtime` | `apt-get install git-lfs` and `git lfs install --system` |

The block sits inside `# >>> pi-bootstrap:git-lfs vN >>>` /
`# <<< pi-bootstrap:git-lfs <<<` markers. If the status above reports
**SKIPPED**, that anchor has moved upstream; add the block by hand.

**The shape a correct fix has to have.**

1. **Use `git lfs install --system`, not the per-user form.** `--system`
   writes the filter config to `/etc/gitconfig`, so it applies to whichever
   user the container runs as. The per-user form writes `~/.gitconfig`, which
   is not in the image and is not persistent.
2. **No credentials belong in the image.** LFS authenticates over HTTPS with
   the same credentials git uses, so `~/.netrc` (kept in
   `data/v2-sessions/<ag-id>/.claude-shared/.netrc` and symlinked per
   session) is what makes it work.

The orchestrator image (`environments/nanoclaw-mnemon/Dockerfile`) installs
`git-lfs` the same way.

**Checks worth running in the agent container** (a live one, not a throwaway
`docker run`; see the media-tools section for why):

```
git lfs version
git config --system --get-regexp '^filter\.lfs'   # should list clean/smudge/process
```
