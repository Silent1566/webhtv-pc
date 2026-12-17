package webhtv.spider;

import java.nio.ByteBuffer;
import java.security.AlgorithmParameters;
import java.security.Key;
import java.security.Provider;
import java.security.SecureRandom;
import java.security.Security;
import java.security.spec.AlgorithmParameterSpec;
import javax.crypto.BadPaddingException;
import javax.crypto.Cipher;
import javax.crypto.CipherSpi;
import javax.crypto.IllegalBlockSizeException;
import javax.crypto.NoSuchPaddingException;
import javax.crypto.ShortBufferException;

/**
 * Android 常见的 AES/PKCS7Padding 别名到 JDK SunJCE AES/PKCS5Padding 的桥接。
 *
 * <p>Android 站源（sun.json 的 AppDrama/AppQi 等）直接调用
 * {@code Cipher.getInstance("AES/ECB/PKCS7Padding")} 或 {@code AES/CBC/PKCS7Padding}；
 * OpenJDK 的 SunJCE 只提供 PKCS5Padding（AES 块长 16 时与 PKCS7 填充完全等价）。</p>
 */
public final class AndroidJcaCompat {
    private static volatile boolean installed;

    private AndroidJcaCompat() {
    }

    public static void install() {
        if (installed) {
            return;
        }
        synchronized (AndroidJcaCompat.class) {
            if (installed) {
                return;
            }
            Security.addProvider(new Provider("WebHTVAndroidJca", "1.0", "Android JCA compatibility aliases") {
                {
                    put("Cipher.AES/CBC/PKCS7Padding", AesCbcPkcs7.class.getName());
                    put("Cipher.AES/ECB/PKCS7Padding", AesEcbPkcs7.class.getName());
                }
            });
            installed = true;
        }
    }

    public static final class AesCbcPkcs7 extends DelegatingSpi {
        public AesCbcPkcs7() {
            super("CBC");
        }
    }

    public static final class AesEcbPkcs7 extends DelegatingSpi {
        public AesEcbPkcs7() {
            super("ECB");
        }
    }

    private abstract static class DelegatingSpi extends CipherSpi {
        private final Cipher delegate;

        DelegatingSpi(String mode) {
            try {
                this.delegate = Cipher.getInstance("AES/" + mode + "/PKCS5Padding", "SunJCE");
            } catch (Exception error) {
                throw new IllegalStateException("无法初始化 AES/" + mode + "/PKCS5Padding 代理", error);
            }
        }

        @Override
        protected void engineSetMode(String mode) {
            // 模式已在构造器固化，Cipher.getInstance 解析 transformation 时会再调一次。
        }

        @Override
        protected void engineSetPadding(String padding) throws NoSuchPaddingException {
            if (!"PKCS7Padding".equalsIgnoreCase(padding) && !"PKCS5Padding".equalsIgnoreCase(padding)) {
                throw new NoSuchPaddingException("仅支持 PKCS7Padding/PKCS5Padding：" + padding);
            }
        }

        @Override
        protected int engineGetBlockSize() {
            return delegate.getBlockSize();
        }

        @Override
        protected int engineGetOutputSize(int inputLen) {
            return delegate.getOutputSize(inputLen);
        }

        @Override
        protected byte[] engineGetIV() {
            return delegate.getIV();
        }

        @Override
        protected AlgorithmParameters engineGetParameters() {
            return delegate.getParameters();
        }

        @Override
        protected void engineInit(int opmode, Key key, SecureRandom random) throws java.security.InvalidKeyException {
            delegate.init(opmode, key, random);
        }

        @Override
        protected void engineInit(int opmode, Key key, AlgorithmParameterSpec params, SecureRandom random)
                throws java.security.InvalidKeyException, java.security.InvalidAlgorithmParameterException {
            delegate.init(opmode, key, params, random);
        }

        @Override
        protected void engineInit(int opmode, Key key, AlgorithmParameters params, SecureRandom random)
                throws java.security.InvalidKeyException, java.security.InvalidAlgorithmParameterException {
            delegate.init(opmode, key, params, random);
        }

        @Override
        protected byte[] engineUpdate(byte[] input, int inputOffset, int inputLen) {
            return delegate.update(input, inputOffset, inputLen);
        }

        @Override
        protected int engineUpdate(byte[] input, int inputOffset, int inputLen, byte[] output, int outputOffset)
                throws ShortBufferException {
            return delegate.update(input, inputOffset, inputLen, output, outputOffset);
        }

        @Override
        protected byte[] engineDoFinal(byte[] input, int inputOffset, int inputLen)
                throws IllegalBlockSizeException, BadPaddingException {
            return delegate.doFinal(input, inputOffset, inputLen);
        }

        @Override
        protected int engineDoFinal(byte[] input, int inputOffset, int inputLen, byte[] output, int outputOffset)
                throws ShortBufferException, IllegalBlockSizeException, BadPaddingException {
            return delegate.doFinal(input, inputOffset, inputLen, output, outputOffset);
        }

        @Override
        protected int engineUpdate(ByteBuffer input, ByteBuffer output) throws ShortBufferException {
            return delegate.update(input, output);
        }

        @Override
        protected int engineDoFinal(ByteBuffer input, ByteBuffer output)
                throws ShortBufferException, IllegalBlockSizeException, BadPaddingException {
            return delegate.doFinal(input, output);
        }

        @Override
        protected byte[] engineWrap(Key key) throws IllegalBlockSizeException, java.security.InvalidKeyException {
            return delegate.wrap(key);
        }

        @Override
        protected Key engineUnwrap(byte[] wrappedKey, String wrappedKeyAlgorithm, int wrappedKeyType)
                throws java.security.InvalidKeyException, java.security.NoSuchAlgorithmException {
            return delegate.unwrap(wrappedKey, wrappedKeyAlgorithm, wrappedKeyType);
        }
    }
}
