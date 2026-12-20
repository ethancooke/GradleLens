import groovy.json.JsonOutput
import org.gradle.api.tasks.testing.Test
import org.gradle.api.tasks.testing.TestDescriptor
import org.gradle.api.tasks.testing.TestListener
import org.gradle.api.tasks.testing.TestResult

class CaseProbe(private val task: String) : TestListener {
    override fun afterTest(descriptor: TestDescriptor, result: TestResult) {
        val row = mapOf(
            "task" to task,
            "suite" to descriptor.parent?.name,
            "className" to descriptor.className,
            "name" to descriptor.name,
            "result" to result.resultType.name,
            "startMs" to result.startTime,
            "endMs" to result.endTime,
            "failures" to result.failures.size
        )
        println("CASE " + JsonOutput.toJson(row))
    }
}

gradle.lifecycle.beforeProject {
    tasks.withType<Test>().configureEach {
        addTestListener(CaseProbe(path))
    }
}
