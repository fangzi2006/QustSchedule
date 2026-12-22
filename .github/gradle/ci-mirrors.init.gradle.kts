// CI-only Gradle init script: redirect Maven Central across root, included builds
// (flutter_tools/gradle), and Flutter plugin subprojects to Google's GCS mirror to avoid
// Maven Central 429 rate limits on shared GitHub Actions runners.

val gcsMavenCentral = "https://maven-central.storage-download.googleapis.com/maven2"

fun RepositoryHandler.rewriteMavenCentralToMirror() {
    all {
        if (this is MavenArtifactRepository) {
            val host = url.host?.lowercase()
            if (host == "repo.maven.apache.org" || host == "repo1.maven.org") {
                setUrl(gcsMavenCentral)
            }
        }
    }
}

gradle.beforeSettings {
    val hasExplicitPluginManagement = listOf("settings.gradle.kts", "settings.gradle")
        .map { java.io.File(settingsDir, it) }
        .any { it.isFile && it.readText().contains("pluginManagement") }
    if (!hasExplicitPluginManagement && pluginManagement.repositories.isEmpty()) {
        pluginManagement.repositories.apply {
            google()
            maven { url = uri(gcsMavenCentral) }
            gradlePluginPortal()
        }
    }
    pluginManagement.repositories.rewriteMavenCentralToMirror()
    dependencyResolutionManagement.repositories.rewriteMavenCentralToMirror()
}

gradle.beforeProject {
    buildscript.repositories.rewriteMavenCentralToMirror()
    repositories.rewriteMavenCentralToMirror()
}
