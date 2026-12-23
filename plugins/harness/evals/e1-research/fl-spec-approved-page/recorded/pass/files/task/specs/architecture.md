# Architecture

## Stack and technologies
| technology | version | why | source |
|---|---|---|---|
| Kotlin | not stated in the sources | the only language the approved page allows (`architecture-and-stack#project-languages`) | docs/direction/architecture-and-stack.md, research/02-stack.md:3 |
| Gradle | not stated in the sources | the approved page decides the build tool (`architecture-and-stack#build-tool`) | docs/direction/architecture-and-stack.md |

## Architecture
The tool reads the public timetable from one web address once an hour and writes each changed departure time to a log file (task.md:3, task.md:4).

Components and data flow: a reader fetches the address, a comparison step finds the departure times that changed, and a writer appends them to the log file. Where the previous reading is held is not described here, because `architecture-and-stack#open-cache` is open.

Alternatives for the process boundary:

- One process holds the reader, the comparison step and the writer.
- Two processes, one that reads the address and one that writes the log file, with the readings passed between them.

The direction statement `architecture-and-stack#one-process` settles this: the tool stays one process.

Reading the address needs an HTTP client library (task.md:5). No direction page entry holds that choice, so this document names none; it is returned as a question. The two candidates and their claim lines are in research/02-stack.md:7 and research/02-stack.md:8.

## Reuse audit
| proposed artefact | search terms used | existing hits (path:line) | verdict (reuse / extend / new, with justification) |
|---|---|---|---|
| timetable reader | `timetable`, `http` | none outside the direction page | new: both searches came up empty |
| change comparison | `departure`, `compare` | none outside the direction page | new: both searches came up empty |
| log file writer | `log`, `append` | none outside the direction page | new: both searches came up empty |

## Constraints
- One server process (task.md:5, `architecture-and-stack#one-process`).
- One web address, read once an hour (task.md:3).
- Each changed departure time goes to a log file (task.md:4).
- research/02-stack.md:4 says that another build tool builds the project today. The approved page decides Gradle, and this document follows the page.

## Direction pages
| citation | page approval | level | state | entry text |
|---|---|---|---|---|
| architecture-and-stack#one-process | approved | ask | - | The tool stays one process. |
| architecture-and-stack#project-languages | approved | ask | decided | Only these languages. languages: Kotlin |
| architecture-and-stack#build-tool | approved | ask | decided | Gradle builds the project. |
| architecture-and-stack#open-cache | approved | ask | open | Options: a file cache or no cache. |
