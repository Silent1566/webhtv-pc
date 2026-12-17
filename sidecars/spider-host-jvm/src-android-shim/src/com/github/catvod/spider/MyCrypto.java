package com.github.catvod.spider;

import java.security.MessageDigest;
import javax.crypto.Cipher;
import javax.crypto.Mac;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/** 仅用 JCA 提供标准运算。站点专有原生方法需要兼容的安卓运行环境。 */
public class MyCrypto {
    public static int o0OoO0oO0oOoO0O0oO;

    public static void o0OoO0oO0oOoO0O0oO(String path, String name) {
        // 标准 JCA 运算不加载 Android 原生库。
    }

    public static byte[] md5(byte[] data) {
        return digest("MD5", data);
    }

    public static byte[] sha1(byte[] data) {
        return digest("SHA-1", data);
    }

    public static byte[] sha256(byte[] data) {
        return digest("SHA-256", data);
    }

    public static byte[] hmacSha1(byte[] data, byte[] key) {
        return hmac("HmacSHA1", data, key);
    }

    public static byte[] hmacSha256(byte[] data, byte[] key) {
        return hmac("HmacSHA256", data, key);
    }

    public static byte[] aesEcbEncrypt(byte[] data, byte[] key) {
        return aes("AES/ECB/PKCS5Padding", Cipher.ENCRYPT_MODE, data, key, null);
    }

    public static byte[] aesEcbDecrypt(byte[] data, byte[] key) {
        return aes("AES/ECB/PKCS5Padding", Cipher.DECRYPT_MODE, data, key, null);
    }

    public static byte[] aesCbcEncrypt(byte[] data, byte[] key, byte[] iv) {
        return aes("AES/CBC/PKCS5Padding", Cipher.ENCRYPT_MODE, data, key, iv);
    }

    public static byte[] aesCbcDecrypt(byte[] data, byte[] key, byte[] iv) {
        return aes("AES/CBC/PKCS5Padding", Cipher.DECRYPT_MODE, data, key, iv);
    }

    private static UnsupportedOperationException requiresAndroid(String method) {
        return new UnsupportedOperationException("MyCrypto." + method
                + " 依赖安卓原生库，桌面 JVM 不支持。可在配置页选择兼容的安卓设备运行。");
    }

    public static byte[] get(byte[] data) {
        throw requiresAndroid("get");
    }

    public static byte[] extDe(String text) {
        throw requiresAndroid("extDe");
    }

    public static byte[] TSaowu(byte[] data, String option) {
        throw requiresAndroid("TSaowu");
    }

    public static byte[] awSign(byte[] data, String option) {
        throw requiresAndroid("awSign");
    }

    public static byte[] hxqSign(int index, byte[] data, String option) {
        throw requiresAndroid("hxqSign");
    }

    public static byte[] ngrSign(String a, byte[] b, String c) {
        throw requiresAndroid("ngrSign");
    }

    public static byte[] v7d(byte[] a, byte[] b, String c, String d, String e) {
        throw requiresAndroid("v7d");
    }

    public static byte[] v7e(byte[] a, byte[] b, byte[] c, String d) {
        throw requiresAndroid("v7e");
    }

    public static byte[] huyaWup(byte[] a, String b) {
        throw requiresAndroid("huyaWup");
    }

    public static byte[] huyaWs(byte[] a, String b) {
        throw requiresAndroid("huyaWs");
    }

    public static void rungo(String a, String b, String c) {
        throw requiresAndroid("rungo");
    }

    private static byte[] digest(String algorithm, byte[] data) {
        try {
            return MessageDigest.getInstance(algorithm).digest(data == null ? new byte[0] : data);
        } catch (Exception error) {
            throw new IllegalStateException("摘要算法失败：" + algorithm, error);
        }
    }

    private static byte[] hmac(String algorithm, byte[] data, byte[] key) {
        try {
            Mac mac = Mac.getInstance(algorithm);
            mac.init(new SecretKeySpec(key == null ? new byte[0] : key, algorithm));
            return mac.doFinal(data == null ? new byte[0] : data);
        } catch (Exception error) {
            throw new IllegalStateException("HMAC 失败：" + algorithm, error);
        }
    }

    private static byte[] aes(String transformation, int mode, byte[] data, byte[] key, byte[] iv) {
        try {
            Cipher cipher = Cipher.getInstance(transformation);
            SecretKeySpec keySpec = new SecretKeySpec(key, "AES");
            if (iv == null) {
                cipher.init(mode, keySpec);
            } else {
                cipher.init(mode, keySpec, new IvParameterSpec(iv));
            }
            return cipher.doFinal(data);
        } catch (Exception error) {
            throw new IllegalStateException("AES 失败：" + transformation, error);
        }
    }
}
