# How I used AI

## Tools used
- Claude (claude.ai chat, with a shell on my machine for read-only checks and, when I asked, a few file edits).
- ChatGPT, only to review the wording of my written answers.

## How I used them
I used Claude as a technical learning and troubleshooting assistant throughout the assignment. It helped explain unfamiliar errors, suggest possible causes, review configuration changes, and identify areas that needed further investigation.

I asked follow-up questions whenever I was unsure about a recommendation, checked command outputs and configuration values, and decided which changes to apply or defer. I also used AI assistance to review security and backup configurations.

The final fixes were tested where possible, and I documented limitations and items that still need attention rather than presenting unverified changes as successful.

**Who changed what:** I ran every command and made the edits for Issues 1-7 and the web, Redis and setup security fixes, using explanations and snippets from Claude. At my request Claude edited these files directly: `docker-compose.yml` (secrets moved to `.env`, backup env vars, MinIO bind), `edge/nginx.conf` (`client_max_body_size`), `backup/backup.sh` and `.env.example`. It also drafted `INCIDENT.md` and this file, which I reviewed and corrected.

## Key prompts (paraphrased)
- "The order lookup takes ~3.5s (`curl` `time_total`). Why, and what should I check first?" (led to `EXPLAIN` on the query and the missing index, instead of guessing).
- "`/app` still returns some 502s although other requests succeed on one upstream. Why is it intermittent?" (led to the `app2` port mismatch and nginx's `fail_timeout` behavior).
- "Why remove `proxy_next_upstream off;`, and does it affect the other fixes?" (checked the `location` scope before editing).
- "The object cache shows errors. What do I check in Redis?" (`INFO memory`: `maxmemory 1mb` with `noeviction`).
- "Which of these security findings can I actually prove, and how do I test each one?" (turned each suspicion into evidence before fixing).
- "Review the backup job: what can fail silently?" (found the missing `pipefail`, then proved it with a failing run).

## When the AI was wrong or risky
- **Bind-mount assumption.** After I edited `edge/nginx.conf`, Claude told me to run `nginx -t` and restart the edge. It failed with `/etc/nginx/nginx.conf: No such file`, and `/app` kept returning 502. `vi` had written a new file, and the single-file bind mount still pointed at the old one. I confirmed it from the mount line in `docker-compose.yml`, recreated the container with `--force-recreate`, and got 30/30 requests at 200. I used the same rule for later config changes.
- **Commands that didn't work as written.** A `curl` with an unquoted `?` failed under zsh, and a Redis password check read a variable the container didn't have. I caught both from the output and corrected them.
- **Edits that didn't land.** Several of my own edits didn't take effect (the Redis config still showed the old values after a recreate, a pool setting was appended instead of replaced, nginx headers were pasted outside a `location` block and crash-looped the edge). I now check each edit with `grep`/`cat` and the live value before moving on.
- **Overreach risk.** Putting new random passwords in `.env` would have broken DB logins, because the real passwords live in the database volume. I kept the existing values and documented rotation as a follow-up.

## What I'd never let an AI do unchecked on a production server
- Restart, recreate or scale services, or change a database schema or users, without me reading the change and the rollback first.
- Rotate or delete credentials, or rewrite git history.
- Change IAM or firewall rules, or run commands copied from an AI answer without reading what they do.
