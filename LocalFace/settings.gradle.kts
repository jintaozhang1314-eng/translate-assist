pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }; dependencyResolutionManagement { repositories { google(); mavenCentral() } }; rootProject.name="LocalFace"; include(":app")

// Optional, lightweight device-side test harness; never part of the production APK.
if (providers.gradleProperty("codecTests").orNull == "true") include(":codec-test-app")
