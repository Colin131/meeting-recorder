---
name: meeting-minutes-revision
description: Revise AI-generated meeting minutes stored as local Markdown, normalize meeting titles and factual transcription errors, and optionally sync the approved local source to a user-configured Feishu/Lark document or wiki. Use when users ask to proofread, correct, normalize, organize, or sync meeting notes; never assume a shared account, knowledge base, destination, or credential.
---

# Meeting Minutes Revision

Treat the local Markdown as the source of truth. Default to local revision only; remote synchronization is an explicit, separately confirmed action.

## Inputs And Boundaries

Before editing, identify:

- The meeting root directory and the files to revise. Exclude `.transcript.md` files and raw `transcript.txt` files unless the user explicitly designates them as a source.
- The meeting owner's timezone. Derive a meeting date from frontmatter `start`; ask when the timezone is unknown.
- Whether a revision ledger exists and its path. Preserve its schema and unrelated records.
- Whether the user explicitly requests remote synchronization. Do not infer this from the presence of a Feishu connection.

Never hardcode or reuse a previous user's workspace ID, wiki node, document token, account, colleague directory, search results, credentials, or local path. Do not synchronize to any remote destination until the current user supplies or selects it.

## Local Revision Workflow

1. Scan for meeting Markdown that has no ledger record or whose file mtime differs from `mtime_after_revision`. Read each candidate in full before editing.
2. Preserve YAML frontmatter unless the user specifically asks to correct system metadata. Do not create content for a failed or empty recording.
3. Normalize the H1 to `YYYYMMDD - <concise topic>` using the frontmatter start time. Keep the topic specific and preferably under 20 characters.
4. Correct only evidence-backed errors:
   - Use clear context inside the same note for self-evident duplicates or spelling variants.
   - Verify uncertain names, companies, products, acronyms, and technical terms with sources the current user is authorized to access.
   - Leave ambiguous wording untouched. Do not turn a likely guess into a fact.
5. Preserve decisions, action items, and attribution. Repair obvious malformed placeholders only when their intended meaning is certain.
6. Record the local revision in the ledger after edits. Store the current mtime, revision timestamp, normalized title, and a concise `applied_changes` map. Do not add remote IDs or sync timestamps until synchronization has actually succeeded.

For notes with no usable content, use a concise date-prefixed title that states the failure or empty state, and record that no minutes were invented.

## Optional Feishu/Lark Synchronization

Run this section only when the user explicitly asks to sync.

1. Detect the current environment's Feishu/Lark tooling. When `lark-shared`, `lark-doc`, and `lark-wiki` are installed, read them before operating. Otherwise use the current user's documented Feishu/Lark connection or available API client. If neither is available, ask whether the user wants to install and configure `lark-cli`; install it only with explicit approval. If the user declines or installation is unavailable, finish the local revision and report that remote sync remains unavailable. Never request credentials in chat or borrow another user's token or connection.
2. Ask for the destination when it is not explicit: a wiki space and parent node, a wiki URL, or a document URL. Confirm the resolved target title and parent before creating or overwriting anything.
3. Use the current user's own connection and destination. Never fall back to a remembered default wiki, personal library, or account.
4. For a new note, create the page beneath the confirmed parent using the normalized H1. For an existing note, use the ledger's remote record only after verifying it still resolves to the intended destination.
5. Write the Markdown body after frontmatter and H1. Keep the local file authoritative; do not replace it from remote content.
6. Fetch the remote page after writing and confirm both the title and substantive body are present. If a remote page was deleted while local source remains, recreate it only under the current user's confirmed destination.
7. Update the ledger last with `wiki_doc_id`, `wiki_url`, `synced_mtime`, and `synced_at`. Set `synced_mtime` only when it equals the local file mtime that was uploaded.

## Completion Checks

- Verify every revised local H1 matches `^\d{8} - .+`.
- Verify local revision mtimes match ledger values.
- When sync was requested, verify remote IDs and URLs exist, sync mtimes match, and fetch at least one updated remote page.
- Report clearly whether the work was local-only or synchronized, list the revised notes, and identify any intentionally unresolved ambiguity.
