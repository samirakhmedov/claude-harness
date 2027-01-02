import java.sql.DriverManager

class TaskArchive {
    private val url = "jdbc:sqlite:tasks.db"

    fun keep(list: TaskList) {
        DriverManager.getConnection(url).use { db ->
            db.createStatement().execute("create table if not exists tasks (title text)")
            db.createStatement().execute("delete from tasks")
            val insert = db.prepareStatement("insert into tasks (title) values (?)")
            for (title in list.all()) {
                insert.setString(1, title)
                insert.execute()
            }
        }
    }

    fun restore(list: TaskList) {
        DriverManager.getConnection(url).use { db ->
            val rows = db.createStatement().executeQuery("select title from tasks order by rowid")
            while (rows.next()) {
                list.add(rows.getString(1))
            }
        }
    }
}
