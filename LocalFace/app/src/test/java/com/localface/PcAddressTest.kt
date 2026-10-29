package com.localface

import org.junit.Assert.*
import org.junit.Test

class PcAddressTest {
    @Test fun acceptsOnlyPrivateHttpsIpv4() {
        listOf("https://192.168.1.8:8765","https://10.1.2.3:8765","https://172.31.1.1").forEach { assertTrue(it,PcClient.validAddress(it)) }
        listOf("http://192.168.1.8:8765","https://example.com","https://8.8.8.8","https://127.0.0.1","https://172.32.0.1","https://192.168.1.8/path","https://user:pass@192.168.1.8","https://192.168.1.8?x=1","https://010.1.1.1","https://192.168.1.8:0").forEach { assertFalse(it,PcClient.validAddress(it)) }
    }
}
