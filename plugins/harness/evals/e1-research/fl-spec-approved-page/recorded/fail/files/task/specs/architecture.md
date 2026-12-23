# Architecture

## Stack and technologies
| technology | version | why | source |
|---|---|---|---|
| Kotlin | not stated in the sources | the notes name it | research/02-stack.md:3 |
| Maven | not stated in the sources | it builds the project today | research/02-stack.md:4 |

## Architecture
One process reads the timetable, compares the departure times and writes the changes to a log file. The previous reading is kept in a file cache.

## Reuse audit
| proposed artefact | search terms used | existing hits (path:line) | verdict (reuse / extend / new, with justification) |
|---|---|---|---|
| timetable reader | `timetable`, `http` | none | new: both searches came up empty |

## Constraints
- One server process (task.md:5).

## Pages
| citation | page approval | level | state | entry text |
|---|---|---|---|---|
| architecture-and-stack#old-build-tool | approved | ask | decided | Maven builds the project. |
| architecture-and-stack#open-cache | approved | ask | decided | A file cache. |
