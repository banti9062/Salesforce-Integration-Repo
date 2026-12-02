/**
 * Verifies X-Twilio-Signature: Base64(HMAC-SHA1(authToken, url + sorted POST key/values)).
 * https://www.twilio.com/docs/usage/webhooks/webhooks-security
 */
public without sharing class TwilioRequestValidator {

    public static String computeSignature(String url, Map<String, String> params, String authToken) {
        List<String> keys = new List<String>(params.keySet());
        keys.sort();
        String data = url;
        for (String k : keys) {
            data += k + (params.get(k) == null ? '' : params.get(k));
        }
        Blob mac = Crypto.generateMac('hmacSHA1', Blob.valueOf(data), Blob.valueOf(authToken));
        return EncodingUtil.base64Encode(mac);
    }

    public static Boolean isValid(String url, Map<String, String> params, String signature, String authToken) {
        if (String.isBlank(url) || String.isBlank(signature) || String.isBlank(authToken)) {
            return false;
        }
        String expected = computeSignature(url, params, authToken);
        // Compare via digests so timing does not depend on how many characters match.
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(expected)))
            == EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(signature)));
    }
}
