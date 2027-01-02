### architecture-and-stack#data-store
- what: SQLite is the data store of the app
- why: the titles have to be there after a restart
- option: SQLite database - app/build.gradle.kts:5
- option: Text file - unverified
- where: app/src/TaskArchive.kt, app/build.gradle.kts
- rule: The app keeps its data in a SQLite database.
