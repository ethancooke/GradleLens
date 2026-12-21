initscript {
    dependencies {
        classpath(files(java.io.File(gradle.gradleUserHomeDir, "gradlelens/gradlelens-collector.jar")))
    }
}

if (java.io.File(gradle.gradleUserHomeDir, "gradlelens/gradlelens-collector.jar").isFile) {
    apply(mapOf("plugin" to initscript.classLoader.loadClass("com.gradlelens.collector.GradleLensPlugin")))
}
