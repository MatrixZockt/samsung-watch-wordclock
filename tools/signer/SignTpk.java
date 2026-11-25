import org.tizen.nativecommon.build.NativeSigner;
import org.tizen.tpklib.core.sign.ISigner;
import org.tizen.tpklib.TPK;

/**
 * Sign an unpacked TPK directory with Tizen's own signer.
 *
 *   java SignTpk <package-dir> <package-dir> <scratch-dir> <profiles.xml> <profile-name>
 *
 * This is the library `tizen package` uses; driving it directly skips the
 * project/build.info plumbing that rejects a hand-built SDK. It writes
 * author-signature.xml and signature1.xml into the package directory.
 */
public class SignTpk {
    public static void main(String[] a) throws Exception {
        TPK t = new TPK();
        t.setOutputStream(System.out);
        t.setErrorStream(System.err);
        ISigner s = new NativeSigner();
        t.signing(a[0], a[1], a[2], a[3], a[4], s);
        System.out.println("SIGN-OK");
    }
}
