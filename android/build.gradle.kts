allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}

subprojects {
    project.evaluationDependsOn(":app")
}

subprojects {
    if (name == "app") return@subprojects
    afterEvaluate {
        extensions.findByType<com.android.build.gradle.BaseExtension>()?.apply {
            if (namespace.isNullOrEmpty()) {
                namespace = project.group.toString()
            }
            compileSdkVersion(36)
        }
    }
    tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().configureEach {
        val javaTaskName = name.replace("Kotlin", "JavaWithJavac")
        compilerOptions.jvmTarget.set(
            project.provider {
                val javaTask = project.tasks.findByName(javaTaskName) as? JavaCompile
                val target = javaTask?.targetCompatibility
                    ?: project.extensions.findByType<com.android.build.gradle.BaseExtension>()
                        ?.compileOptions?.targetCompatibility?.toString()
                    ?: "17"
                org.jetbrains.kotlin.gradle.dsl.JvmTarget.fromTarget(target)
            }
        )
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
