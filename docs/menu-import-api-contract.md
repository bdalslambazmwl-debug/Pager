# Raneen Menu Import — draft contract (schema-independent)

This contract defines the browser/Edge Function boundary only. It does not prescribe database table names or columns. Those must be derived from the read-only Supabase audit before implementation.

## 1. Create an import draft

Request (multipart upload or a short-lived private-storage object reference):

```json
{
  "restaurant_id": "authenticated restaurant UUID",
  "source": {
    "kind": "image",
    "file_name": "menu.jpg",
    "mime_type": "image/jpeg",
    "size_bytes": 123456
  },
  "locale": "ar"
}
```

Allowed source kinds: `image` and `pdf`. The server must independently verify the authenticated owner, restaurant access, actual file signature, MIME type, size, and PDF page count. The restaurant identifier is a request hint, never proof of authorization.

Successful response:

```json
{
  "draft_id": "opaque draft identifier",
  "status": "needs_review",
  "source": { "kind": "image" },
  "items": [
    {
      "row_id": "opaque row identifier",
      "category_name": "المشروبات",
      "name": "قهوة",
      "description": null,
      "price": 12,
      "confidence": {
        "name": "high",
        "price": "high",
        "category": "medium"
      },
      "warnings": []
    }
  ],
  "summary": {
    "total_rows": 1,
    "ready_rows": 1,
    "needs_review_rows": 0
  }
}
```

All identifiers above are illustrative opaque values, not database IDs. Confidence is an extraction-quality hint, not a validation result. Missing or ambiguous prices must be `null`, never inferred.

## 2. Draft row validation

- `name` is required after owner review and must be trimmed.
- `price` is a finite non-negative number after owner review; currency precision/rounding must follow the existing menu schema once audited.
- `category_name` may be blank during review. The owner must select or create a category at confirmation time.
- `description` is optional plain text.
- The UI must render OCR-derived text as text, not executable HTML.
- Duplicate-looking rows should be flagged for review, not silently removed.

## 3. Explicit confirmation

Only after the owner reviews and confirms the draft, send a separate request:

```json
{
  "draft_id": "opaque draft identifier",
  "confirmed_rows": [
    {
      "row_id": "opaque row identifier",
      "name": "قهوة",
      "description": null,
      "price": 12,
      "category": {
        "mode": "existing",
        "category_id": "existing category identifier"
      }
    }
  ]
}
```

For a new category use `{"mode":"new","name":"المشروبات"}`. The server must re-check ownership and validate every row in one transaction. A confirmation must be idempotent so a repeated network request cannot insert the same rows twice.

## 4. Error contract

Return a stable machine-readable code and a safe Arabic-facing message. Suggested codes:

- `UNAUTHENTICATED`
- `RESTAURANT_ACCESS_DENIED`
- `UNSUPPORTED_FILE_TYPE`
- `FILE_TOO_LARGE`
- `PDF_PAGE_LIMIT_EXCEEDED`
- `TEXT_NOT_RECOGNIZED`
- `DRAFT_EXPIRED`
- `ROW_VALIDATION_FAILED`
- `CATEGORY_NOT_FOUND`
- `ALREADY_CONFIRMED`
- `TEMPORARY_PROVIDER_ERROR`

Do not return provider secrets, raw stack traces, signed storage credentials, or private source URLs to the browser.

## 5. Lifecycle and privacy

Draft states: `processing`, `needs_review`, `confirmed`, `failed`, `expired`.

- A failed OCR attempt must not write to public menu tables.
- Abandoned drafts and source files need a documented retention/cleanup period before release.
- Source files remain private and are accessible only to the authorized owner/server workflow.
- Log status and safe error codes, not full menu images or unnecessary extracted personal data.

## 6. Release gates

Do not implement persistence, storage policies, SQL migrations, or Edge Function database calls until the audit confirms actual columns, RLS policies, Storage buckets/policies, and existing RPC signatures. Keep this feature isolated from live customer ordering, cashier screens, reports, and the cashier-only mode.
