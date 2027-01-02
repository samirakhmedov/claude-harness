### interfaces-and-contracts#error-contract
- what: add returns false for an empty title and keeps nothing
- why: the caller has to learn of the refusal, and an empty title is an expected input rather than a fault
- option: Return a Boolean from add - app/src/TaskList.kt
- option: Throw IllegalArgumentException from add - unverified
- where: app/src/TaskList.kt
- rule: A refused input is reported by a false return value.
