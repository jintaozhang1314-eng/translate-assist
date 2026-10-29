plugins { id("com.android.application"); id("org.jetbrains.kotlin.android") }
val sharedDir=layout.buildDirectory.dir("generated/shared-codec")
val copySharedCodec by tasks.registering(Sync::class) {
    from("../app/src/main/java")
    include("com/localface/CodecSurface.kt","com/localface/VideoChunkEncoder.kt","com/localface/VideoAssembler.kt","com/localface/ChunkStore.kt","com/localface/ProcessingOptions.kt","com/localface/PcClient.kt")
    into(sharedDir)
}
android {
    namespace="com.localface.codectest"
    compileSdk=35
    defaultConfig { applicationId="com.localface.codectest";minSdk=29;targetSdk=35;testInstrumentationRunner=providers.gradleProperty("networkTestRunner").orNull ?: "com.localface.CodecSelfTest" }
    compileOptions { sourceCompatibility=JavaVersion.VERSION_17;targetCompatibility=JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget="17" }
    sourceSets {
        getByName("main").java.srcDir(sharedDir)
        getByName("main").res.srcDir("../app/src/main/res")
        getByName("androidTest").java.srcDir("../app/src/androidTest/java")
        getByName("androidTest").assets.srcDir("../app/src/androidTest/assets")
    }
}
tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().configureEach { dependsOn(copySharedCodec) }
