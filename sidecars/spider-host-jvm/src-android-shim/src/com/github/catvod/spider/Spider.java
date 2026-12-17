package com.github.catvod.spider;

/**
 * 旧版 CatVod/TVBox 的 com.github.catvod.spider.Spider 基类垫片。
 *
 * <p>sun.json 的 XBPQPlay extends com.github.catvod.spider.Spider，但合包时该基类未随包提供；
 * 它只调用 super.&lt;init&gt;() 与 super.init(Context, String)，继承现代基类即可。</p>
 */
public class Spider extends com.github.catvod.crawler.Spider {
}
