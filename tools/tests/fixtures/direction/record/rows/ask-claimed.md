# Aspect decisions

### architecture-and-stack#data-store
- what: Use SQLite
- why: One file holds the data
- option: Use SQLite - app/store.py
- option: Use plain files - unverified
- where: app/store.py
- rule: SQLite holds the data.
- field: dependencies
- value: ["org.xerial:sqlite-jdbc"]
- question: card-Q1
- label: Use SQLite
