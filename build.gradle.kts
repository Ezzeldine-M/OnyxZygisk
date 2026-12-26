import com.android.build.api.dsl.LibraryExtension

plugins {
    alias(libs.plugins.agp.lib) apply false
}

fun String.execute(currentWorkingDir: File = file("./")): String =
    providers.exec {
        workingDir = currentWorkingDir
        commandLine = split("\\s".toRegex())
    }.standardOutput.asText.get().trim()

val gitCommitHash = "git rev-parse --verify --short HEAD".execute()

val moduleId by extra("ezzzygisk")
val moduleName by extra("Ezzeldine Zygisk")
// The Magisk app compares versionCode and never the version string, so the code
// is derived from the version name: MAJOR*10000 + MINOR*100 + PATCH.
// 1.0 = 10000, 1.0.1 = 10001, 1.1 = 10100. The release workflow passes both
// values from its version input; the defaults are what a plain local build
// produces, and they match the version the released module ships with.
val verName by extra(providers.gradleProperty("verName").getOrElse("1.0"))
val verCode by extra(providers.gradleProperty("verCode").map { it.toInt() }.getOrElse(10000))
val commitHash by extra(gitCommitHash)
val minAPatchVersion by extra(10762)
val minKsuVersion by extra(10940)
val minKsudVersion by extra(11425)
val maxKsuVersion by extra(30000)
val minMagiskVersion by extra(26402)
val workDirectory by extra("/data/adb/ezzzygisk")

val androidMinSdkVersion by extra(26)
val androidTargetSdkVersion by extra(36)
val androidCompileSdkVersion by extra(36)
val androidBuildToolsVersion by extra("36.0.0")
// Don't update NDK unless after careful and detailed tests,
// as explained in https://github.com/JingMatrix/NeoZygisk/pull/36
val androidCompileNdkVersion by extra("27.2.12479018")
val androidSourceCompatibility by extra(JavaVersion.VERSION_21)
val androidTargetCompatibility by extra(JavaVersion.VERSION_21)

tasks.register("Delete", Delete::class) {
    delete(rootProject.layout.buildDirectory)
}

fun Project.configureBaseExtension() {
    extensions.findByType(LibraryExtension::class)?.run {
        namespace = "org.matrix.zygisk"
        compileSdk = androidCompileSdkVersion
        ndkVersion = androidCompileNdkVersion
        buildToolsVersion = androidBuildToolsVersion

        defaultConfig {
            minSdk = androidMinSdkVersion
        }

        lint {
            abortOnError = true
        }
    }
}

subprojects {
    plugins.withId("com.android.library") {
        configureBaseExtension()
    }
}
