package com.localface

import android.app.Activity
import android.app.Instrumentation
import android.os.Bundle
import android.security.NetworkSecurityPolicy
import org.json.JSONObject
import java.net.URL
import java.security.MessageDigest
import javax.net.ssl.HttpsURLConnection

/** Uses an isolated development server; never requires personal media or production pairing keys. */
class PcNetworkSelfTest: Instrumentation() {
    private lateinit var arguments: Bundle
    override fun onCreate(arguments: Bundle?) { super.onCreate(arguments);this.arguments=arguments ?: Bundle();start() }
    override fun onStart() {
        val prefs=targetContext.getSharedPreferences("pc",0)
        val address=arguments.getString("address")!!
        val pin=arguments.getString("pin")!!
        val key=arguments.getString("key")!!
        var tests=0
        try {
            prefs.edit().clear().putString("address",address).putString("pin",pin).putString("key",key).commit()
            val client=PcClient(targetContext)
            check(client.json("/v1/health").getInt("api")==1);tests++
            prefs.edit().putString("pin",if(pin.startsWith("0")) "1"+pin.substring(1) else "0"+pin.substring(1)).commit()
            var rejected=false
            try { PcClient(targetContext).json("/v1/health") } catch(_: Exception) { rejected=true }
            check(rejected) { "Wrong certificate pin was accepted" };tests++
            prefs.edit().putString("pin",pin).putString("key","x".repeat(43)).commit()
            rejected=false
            try { PcClient(targetContext).json("/v1/health") } catch(_: Exception) { rejected=true }
            check(rejected) { "Wrong pairing key was accepted" };tests++
            prefs.edit().putString("key",key).commit()
            val job=client.json("/v1/jobs","POST","{}".toByteArray()).getString("id")
            val first="video-part1".toByteArray();val second="-part2".toByteArray();val photo="photo".toByteArray()
            check(client.upload(job,"video",0,first,first.size)==first.size.toLong())
            check(client.json("/v1/jobs/$job").getJSONObject("offsets").getLong("video")==first.size.toLong())
            client.upload(job,"video",first.size.toLong(),second,second.size)
            client.upload(job,"photo",0,photo,photo.size)
            fun sha(data: ByteArray)=MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }
            val hashes=JSONObject().put("video",sha(first+second)).put("photo",sha(photo))
            client.json("/v1/jobs/$job/start","POST",hashes.toString().toByteArray())
            for(i in 0..50) { if(client.json("/v1/jobs/$job").getString("state")=="done") break;Thread.sleep(100) }
            val download=client.connection("/v1/jobs/$job/result","GET")
            try { check(download.responseCode==200);check(download.inputStream.use { it.readBytes() }.contentEquals("test-result".toByteArray())) } finally { download.disconnect() }
            client.json("/v1/jobs/$job","DELETE");tests++
            check(!NetworkSecurityPolicy.getInstance().isCleartextTrafficPermitted);tests++
            // A default platform client must not inherit the PC pin or accept this self-signed server.
            rejected=false
            val platform=URL(address+"/v1/health").openConnection() as HttpsURLConnection
            platform.connectTimeout=10000;platform.readTimeout=10000
            try { platform.inputStream.close() } catch(_: javax.net.ssl.SSLException) { rejected=true } finally { platform.disconnect() }
            check(rejected) { "Default platform TLS unexpectedly trusted the PC certificate" };tests++
            finish(Activity.RESULT_OK,Bundle().apply { putString("stream","PASS: $tests Android pinned HTTPS/auth/upload/download/default-TLS checks") })
        } catch(t: Throwable) { finish(Activity.RESULT_CANCELED,Bundle().apply { putString("stream","FAILED after $tests checks: ${t.stackTraceToString()}") }) }
        finally { prefs.edit().clear().commit() }
    }
}
