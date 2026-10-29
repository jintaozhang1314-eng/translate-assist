import java.security.MessageDigest

plugins { id("com.android.application"); id("org.jetbrains.kotlin.android") }
android {
    namespace="com.localface"
    compileSdk=35
    defaultConfig {
        applicationId="com.localface"
        minSdk=29
        targetSdk=35
        versionCode=4
        versionName="0.3.1-background"
        testInstrumentationRunner="com.localface.CodecSelfTest"
        ndk { abiFilters += "arm64-v8a" }
    }
    compileOptions { sourceCompatibility=JavaVersion.VERSION_17; targetCompatibility=JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget="17" }
    androidResources { noCompress += listOf("onnx","bin") }
    packaging { jniLibs.useLegacyPackaging=true }
}
dependencies {
    implementation("com.google.mlkit:face-detection:16.1.7")
    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.20.0")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}
val verifyModels by tasks.registering {
    doLast {
        val dir=file("src/main/assets/models")
        check(file("src/main/assets/models/manifest.json").exists()) { "Run tools/prepare_models.py before building" }
        val manifest=groovy.json.JsonSlurper().parse(file("src/main/assets/models/manifest.json")) as Map<*,*>
        val files=manifest["files"] as Map<*,*>
        files.forEach { (name,value) ->
            val path=dir.resolve(name.toString())
            check(path.exists()) { "Missing $name. Run tools/prepare_models.py; see README." }
            val digest=MessageDigest.getInstance("SHA-256")
            path.inputStream().use { input -> val buffer=ByteArray(65536);while(true) { val n=input.read(buffer);if(n<0) break;digest.update(buffer,0,n) } }
            val actual=digest.digest().joinToString("") { "%02x".format(it) }
            check(actual==(value as Map<*,*>)["sha256"]) { "Model checksum mismatch: $name" }
        }
    }
}
tasks.named("preBuild").configure { dependsOn(verifyModels) }
