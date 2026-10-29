package com.localface

import android.content.Context
import org.json.JSONObject
import java.net.URL
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.X509Certificate
import javax.net.ssl.*

/** Only an explicitly paired private IPv4 HTTPS endpoint; no redirects or platform-wide trust changes. */
class PcClient(context: Context) {
    private val prefs=context.getSharedPreferences("pc",Context.MODE_PRIVATE)
    private val base=prefs.getString("address","")!!.trimEnd('/')
    private val pin=prefs.getString("pin","")!!.lowercase().replace(":","")
    private val token=prefs.getString("key","")!!
    private val tls: SSLSocketFactory
    init {
        require(validAddress(base)) { "请填写电脑的局域网 HTTPS IPv4 地址，例如 https://192.168.1.8:8765" }
        require(pin.matches(Regex("[0-9a-f]{64}")) && token.length in 32..128) { "请填写电脑显示的完整证书指纹和配对密钥" }
        val manager=object: X509TrustManager {
            override fun getAcceptedIssuers()=emptyArray<X509Certificate>()
            override fun checkClientTrusted(chain: Array<X509Certificate>?,authType: String?) { throw java.security.cert.CertificateException("不支持客户端证书") }
            override fun checkServerTrusted(chain: Array<X509Certificate>?,authType: String?) {
                val leaf=chain?.firstOrNull() ?: throw java.security.cert.CertificateException("电脑未提供证书")
                leaf.checkValidity()
                val actual=MessageDigest.getInstance("SHA-256").digest(leaf.encoded).joinToString("") { "%02x".format(it) }
                if(actual!=pin) throw java.security.cert.CertificateException("电脑证书指纹不匹配；连接已拒绝")
            }
        }
        tls=SSLContext.getInstance("TLS").apply { init(null,arrayOf(manager),SecureRandom()) }.socketFactory
    }
    fun connection(path: String,method: String): HttpsURLConnection {
        require(path.startsWith("/v1/") && !path.contains(".."))
        return (URL(base+path).openConnection() as HttpsURLConnection).apply {
            sslSocketFactory=tls
            // The exact paired certificate, verified by the trust manager, is the trust anchor.
            hostnameVerifier=HostnameVerifier { _,session ->
                val cert=session.peerCertificates.first() as X509Certificate
                MessageDigest.getInstance("SHA-256").digest(cert.encoded).joinToString("") { "%02x".format(it) }==pin
            }
            instanceFollowRedirects=false;connectTimeout=15000;readTimeout=120000;requestMethod=method
            setRequestProperty("Authorization","Bearer $token")
        }
    }
    fun json(path: String,method: String="GET",body: ByteArray?=null): JSONObject {
        val c=connection(path,method)
        try {
            if(body!=null) { c.doOutput=true;c.setFixedLengthStreamingMode(body.size);c.setRequestProperty("Content-Type","application/json");c.outputStream.use { it.write(body) } }
            return response(c)
        } finally { c.disconnect() }
    }
    fun response(c: HttpsURLConnection): JSONObject {
        val code=c.responseCode
        val stream=if(code in 200..299) c.inputStream else c.errorStream
        val text=stream?.use { run { val buffer=ByteArray(16384);var count=0;while(count<buffer.size) { val n=it.read(buffer,count,buffer.size-count);if(n<0) break;count+=n };String(buffer,0,count,Charsets.UTF_8) } } ?: ""
        val result=try { JSONObject(text) } catch(_: Exception) { JSONObject() }
        check(code in 200..299) { result.optString("detail","电脑请求失败（$code）") }
        return result
    }
    fun upload(id: String,kind: String,offset: Long,data: ByteArray,length: Int): Long {
        require(id.matches(Regex("[0-9a-f]{32}")) && kind in listOf("photo","video"))
        val c=connection("/v1/jobs/$id/$kind?offset=$offset","PUT")
        try {
            c.doOutput=true;c.setFixedLengthStreamingMode(length);c.setRequestProperty("Content-Type","application/octet-stream")
            c.outputStream.use { it.write(data,0,length) }
            return response(c).getLong("offset")
        } finally { c.disconnect() }
    }
    companion object {
        fun validAddress(value: String): Boolean = try {
            val url=URL(value)
            val p=url.host.split('.').map { it.toInt() }
            url.protocol=="https" && url.userInfo==null && url.query==null && url.ref==null && url.path in listOf("","/") &&
                (url.port==-1 || url.port in 1..65535) && p.size==4 && url.host==p.joinToString(".") && p.all { it in 0..255 } &&
                (p[0]==10 || p[0]==192 && p[1]==168 || p[0]==172 && p[1] in 16..31)
        } catch(_: Exception) { false }
    }
}
