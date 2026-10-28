package com.translateassist;

import org.junit.Test;
import org.json.*;
import javax.net.ssl.HttpsURLConnection;
import java.io.*;
import java.net.*;
import java.security.cert.Certificate;
import static org.junit.Assert.*;

public class DeepSeekClientTest {
    private static final class FakeConnection extends HttpsURLConnection {
        final ByteArrayOutputStream sent = new ByteArrayOutputStream();
        int status = 200; byte[] response; boolean disconnected; IOException failure;
        FakeConnection() throws Exception {
            super(new URL("https://api.deepseek.com/v1/chat/completions"));
            String result = new JSONObject().put("explain_zh","询价").put("reply_en","My fee is [价格].").put("reply_zh","请填写价格").toString();
            response = new JSONObject().put("choices",new JSONArray().put(new JSONObject().put("finish_reason","stop").put("message",new JSONObject().put("content",result)))).toString().getBytes("UTF-8");
        }
        @Override public int getResponseCode() throws IOException { if (failure != null) throw failure; return status; }
        @Override public InputStream getInputStream() { return new ByteArrayInputStream(response); }
        @Override public OutputStream getOutputStream() { return sent; }
        @Override public void disconnect() { disconnected=true; }
        @Override public void connect() {}
        @Override public boolean usingProxy() { return false; }
        @Override public String getCipherSuite() { return "test"; }
        @Override public Certificate[] getLocalCertificates() { return null; }
        @Override public Certificate[] getServerCertificates() { return null; }
    }
    @Test public void postsExpectedRequestAndClosesConnection() throws Exception {
        FakeConnection c=new FakeConnection();
        DeepSeekClient client=new DeepSeekClient(url -> { assertEquals("https://api.deepseek.com/v1/chat/completions",url.toString()); return c; });
        Translation result=client.translate("How much?","synthetic-test-key");
        assertEquals("My fee is [价格].",result.replyEn);
        assertEquals("POST",c.getRequestMethod()); assertEquals("Bearer synthetic-test-key",c.getRequestProperty("Authorization"));
        assertFalse(c.getInstanceFollowRedirects()); assertEquals(15000,c.getConnectTimeout()); assertEquals(45000,c.getReadTimeout());
        JSONObject sent=new JSONObject(c.sent.toString("UTF-8")); assertTrue(sent.getJSONArray("messages").getJSONObject(1).getString("content").contains("How much?"));
        assertTrue(c.disconnected);
    }
    @Test public void translatesScreenUsingPairedSchemaWithoutGeneratingReply() throws Exception {
        FakeConnection c=new FakeConnection();
        JSONObject response=new JSONObject(new String(c.response,"UTF-8"));
        response.getJSONArray("choices").getJSONObject(0).getJSONObject("message").put("content","{\"segments\":[{\"id\":0,\"zh\":\"您好\"}]}");
        c.response=response.toString().getBytes("UTF-8");
        ScreenTranslation result=new DeepSeekClient(url -> c).translateScreen("Hello","test");
        assertEquals("Hello\n您好",result.copyText());
        JSONObject sent=new JSONObject(c.sent.toString("UTF-8"));
        assertEquals(DeepSeekClient.TRANSLATION_PROMPT,sent.getJSONArray("messages").getJSONObject(0).getString("content"));
        assertFalse(sent.toString().contains("reply_en")); assertTrue(c.disconnected);
    }
    private void statusError(int status, String expected) throws Exception {
        FakeConnection c=new FakeConnection(); c.status=status;
        try { new DeepSeekClient(url -> c).translate("screen","synthetic-test-key"); fail("Expected status error"); }
        catch(DeepSeekClient.UserError e) { assertTrue(e.getMessage(),e.getMessage().contains(expected)); assertFalse(e.getMessage().contains("synthetic-test-key")); }
        assertTrue(c.disconnected);
    }
    @Test public void handlesUnauthorized() throws Exception { statusError(401,"密钥"); }
    @Test public void handlesInsufficientBalance() throws Exception { statusError(402,"余额"); }
    @Test public void handlesRateLimit() throws Exception { statusError(429,"频繁"); }
    @Test public void handlesServerFailureWithoutRawResponse() throws Exception { statusError(503,"503"); }
    @Test public void refusesRedirectRatherThanForwardingCredentials() throws Exception { statusError(302,"302"); }
    @Test public void rejectsMissingKeyWithoutOpeningConnection() throws Exception {
        try { new DeepSeekClient(url -> { throw new AssertionError("Must not connect"); }).translate("screen",""); fail(); }
        catch (DeepSeekClient.UserError e) { assertTrue(e.getMessage().contains("设置")); }
    }
    @Test public void closesConnectionOnTimeout() throws Exception {
        FakeConnection c=new FakeConnection(); c.failure=new SocketTimeoutException();
        try { new DeepSeekClient(url -> c).translate("screen","test"); fail(); } catch(SocketTimeoutException expected) {}
        assertTrue(c.disconnected);
    }
    @Test public void rejectsOversizedResponseAndClosesConnection() throws Exception {
        FakeConnection c=new FakeConnection(); c.response=new byte[256001];
        try { new DeepSeekClient(url -> c).translate("screen","test"); fail(); }
        catch(DeepSeekClient.UserError e) { assertTrue(e.getMessage().contains("过长")); }
        assertTrue(c.disconnected);
    }
    @Test public void rejectsTruncatedCompletion() throws Exception {
        FakeConnection c=new FakeConnection();
        JSONObject response=new JSONObject(new String(c.response,"UTF-8")); response.getJSONArray("choices").getJSONObject(0).put("finish_reason","length"); c.response=response.toString().getBytes("UTF-8");
        try { new DeepSeekClient(url -> c).translate("screen","test"); fail(); }
        catch(DeepSeekClient.UserError e) { assertTrue(e.getMessage().contains("完整")); }
        assertTrue(c.disconnected);
    }
}
