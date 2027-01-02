class TaskList {
    private val titles = mutableListOf<String>()

    fun add(title: String): Boolean {
        if (title.isEmpty()) return false
        titles.add(title)
        return true
    }

    fun all(): List<String> = titles.toList()
}
