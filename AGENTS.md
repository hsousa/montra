# montra

Store screenshot tool shared by several apps. `docs/design.md` is the design: read the section you're touching, and update it in the same change when a decision changes.

## Rules
- Nothing app-specific in this repo: no app names in code, copy, colours, captures or credentials. An app's needs go in its own config folder.
- Written to be open-sourced. Never commit Apple's frames or fonts, or a 3D model whose licence doesn't allow redistribution. Never copy git history from a private repo.
- Stages talk only through the folder layout and manifests in the design. A stage never imports another stage.
- Undocumented simulator behaviour (the Duo's hinge) stays behind `montra pose`.
