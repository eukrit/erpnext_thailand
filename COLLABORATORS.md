# erpnext_thailand — Collaborators

Rule 11. Authoritative list of who has access to what. Update when access changes.

## Owners

| Name | GitHub | Email | Role |
|---|---|---|---|
| Eukrit Kraikosol · อุกฤษ ไกรโกศล | @eukrit | eukrit@goco.bz | Owner |

<!-- Authority for this ENTIRE row — name, Thai spelling AND email:
     human-resources/data/canonical_names.json, people/eukrit-kraikosol.
     Do not retype the Thai from memory; two superseded spellings exist
     (เอกฤทธิ์ ไกรโกศล, เอื้อกฤษ ไกรโกศล).
     This comment used to say "Spelling authority" and covered only the name,
     while the email beside it read eukrit@gmail.com — contradicting the same
     file it cited. That wrong address propagated into 66 COLLABORATORS.md and
     71 COLLABORATORS.md.template files across 80 repos before anyone checked.
     eukrit@gmail.com is a real address and legitimate in the projects that use
     the personal account by design (eukrit-expenses, kids) — it is simply not
     the owner CONTACT for a company repo. -->


## Active collaborators

_(Add a row when granting access. Remove when access is revoked.)_

| Name | GitHub | Email | Domain | Access | Granted | Revoked |
|---|---|---|---|---|---|---|

## Hot-secret access (`roles/secretmanager.secretAccessor` on specific SM secrets)

Restricted by IAM condition where possible. Audit quarterly.

| Person | Secrets | Granted | Reason |
|---|---|---|---|

## Offboarding checklist

1. Revoke GitHub repo collaboration: `gh api -X DELETE repos/eukrit/erpnext_thailand/collaborators/<gh-handle>`
2. Remove from any IAM binding: `gcloud projects remove-iam-policy-binding ai-agents-go --member=user:<email> --role=<role>`
3. Update this file and `SECURITY.md`.
4. If they had hot-secret access, **rotate** the secrets they could read (Rule 12c).
