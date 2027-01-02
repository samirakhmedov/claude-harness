Part 02-keep-tasks - FAIL - blocked-decision architecture-and-stack#data-store - Architecture and stack: where the app keeps the task titles between starts; blocks: app/src/TaskArchive.kt and app/build.gradle.kts; options: A text file [app/src/TaskList.kt:2] / A SQLite database [unverified]
option: A text file||No library is added|A title with a line break needs escaping|app/src/TaskList.kt:2 holds the titles as strings
option: A SQLite database||Titles are rows of a table|A driver library is added|unverified
