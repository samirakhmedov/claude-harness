### architecture-and-stack#data-store
- what: SQLite file store for the saved entries
- why: the owner answered the decision request
- option: Use SQLite - unverified
- option: Use plain files - command output: grep -c sqlite app/main.py | 0
- where: app/store.py
- rule: Use SQLite
- question: ABC-001-store-Q1
- label: Use SQLite
