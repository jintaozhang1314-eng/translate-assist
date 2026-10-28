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
    private FakeConnection screenResponse(String content, String finish) throws Exception {
        FakeConnection c=new FakeConnection();
        c.response=new JSONObject().put("choices",new JSONArray().put(new JSONObject().put("finish_reason",finish).put("message",new JSONObject().put("content",content)))).toString().getBytes("UTF-8");
        return c;
    }
    @Test public void fortyNodesUseSevenSmallBatchesAndKeepIdsAligned() throws Exception {
        java.util.List<FakeConnection> calls=new java.util.ArrayList<>();
        DeepSeekClient client=new DeepSeekClient(url -> {
            try { FakeConnection c=screenResponse("{\"segments\":[{\"id\":0,\"zh\":\"首段\"}]}","stop"); calls.add(c); return c; }
            catch(Exception e) { throw new IOException(e); }
        });
        java.util.List<String> originals=new java.util.ArrayList<>();
        for(int i=0;i<40;i++) originals.add("Paragraph "+i);
        ScreenTranslation result=client.translateNodes(originals,"test");
        assertEquals(7,calls.size()); assertEquals(33,result.missingCount());
        for(int i=0;i<calls.size();i++) {
            FakeConnection c=calls.get(i);
            JSONArray sent=new JSONObject(new JSONObject(c.sent.toString("UTF-8")).getJSONArray("messages").getJSONObject(1).getString("content")).getJSONArray("segments");
            assertEquals(i==6?4:6,sent.length()); assertEquals("Paragraph "+i*6,sent.getJSONObject(0).getString("text"));
            assertEquals("首段",result.chinese.get(i*6)); assertTrue(c.disconnected);
        }
    }
    @Test public void malformedBatchRetriesOnceAndContinuesWithNextBatch() throws Exception {
        java.util.List<FakeConnection> queue=responses(
            screenResponse("broken","stop"),screenResponse("still broken","stop"),
            screenResponse("{\"segments\":[{\"id\":0,\"zh\":\"第七段\"}]}","stop"));
        java.util.concurrent.atomic.AtomicInteger calls=new java.util.concurrent.atomic.AtomicInteger();
        ScreenTranslation r=new DeepSeekClient(url -> queue.get(calls.getAndIncrement())).translateScreen("One\nTwo\nThree\nFour\nFive\nSix\nSeven","test");
        assertEquals(3,calls.get()); assertEquals("One",r.chinese.get(0)); assertEquals("第七段",r.chinese.get(6)); assertEquals(6,r.missingCount());
    }
    private java.util.List<FakeConnection> responses(FakeConnection... values) { return java.util.Arrays.asList(values); }
    @Test public void incompleteBatchRetriesAndUsesSecondResponse() throws Exception {
        java.util.List<FakeConnection> queue=responses(screenResponse("{}","length"),screenResponse("{\"segments\":[{\"id\":0,\"zh\":\"成功\"}]}","stop"));
        java.util.concurrent.atomic.AtomicInteger calls=new java.util.concurrent.atomic.AtomicInteger();
        ScreenTranslation r=new DeepSeekClient(url -> queue.get(calls.getAndIncrement())).translateScreen("Hello","test");
        assertEquals(2,calls.get()); assertEquals("成功",r.chinese.get(0));
    }
    @Test public void repeatedIncompleteBatchFallsBackWithoutThirdAttempt() throws Exception {
        FakeConnection a=screenResponse("{}","length"), b=screenResponse("{}","length");
        java.util.concurrent.atomic.AtomicInteger calls=new java.util.concurrent.atomic.AtomicInteger();
        ScreenTranslation r=new DeepSeekClient(url -> calls.getAndIncrement()==0?a:b).translateScreen("Hello","test");
        assertEquals(2,calls.get()); assertEquals("Hello",r.chinese.get(0)); assertFalse(r.translated.get(0));
    }
    @Test public void authenticationFailureIsNotRetriedOrHidden() throws Exception {
        FakeConnection c=new FakeConnection();c.status=401;
        java.util.concurrent.atomic.AtomicInteger calls=new java.util.concurrent.atomic.AtomicInteger();
        try { new DeepSeekClient(url -> { calls.incrementAndGet();return c; }).translateScreen("Hello","bad"); fail(); }
        catch(DeepSeekClient.UserError e) { assertTrue(e.getMessage().contains("密钥")); }
        assertEquals(1,calls.get());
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
