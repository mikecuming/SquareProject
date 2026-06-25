public with sharing class SquareOAuthService {

    public class AuthStartResponse {
        @AuraEnabled public String authorizeUrl;
        @AuraEnabled public String state;

        public AuthStartResponse(String authorizeUrl, String state) {
            this.authorizeUrl = authorizeUrl;
            this.state = state;
        }
    }

    

    @AuraEnabled
    public static AuthStartResponse getAuthorizeUrl(String returnUrl) {
        Square_Config__mdt cfg = Square_Config__mdt.getInstance('default');
        if (cfg == null) {
            throw new AuraHandledException('Missing Square_Config__mdt record named "default".');
        }
        if (String.isBlank(cfg.Square_Client_Id__c)) {
            throw new AuraHandledException('Square Client Id missing in metadata.');
        }
        if (String.isBlank(cfg.Redirect_URL__c)) {
            throw new AuraHandledException('Square Redirect URL missing in metadata.');
        }

        String state = EncodingUtil.convertToHex(Crypto.generateAesKey(128));

        Square_OAuth_State__c st = new Square_OAuth_State__c();
        st.State__c = state;
        st.Expires_At__c = System.now().addMinutes(10);
        st.Return_Url__c = returnUrl;
        insert st;

        String base = (cfg.Environment__c == 'Sandbox')
            ? 'https://connect.squareupsandbox.com'
            : 'https://connect.squareup.com';

String scopes = 'PAYMENTS_WRITE PAYMENTS_READ MERCHANT_PROFILE_READ ORDERS_READ ORDERS_WRITE ITEMS_READ';

        String authorizeUrl = base + '/oauth2/authorize'
            + '?client_id=' + EncodingUtil.urlEncode(cfg.Square_Client_Id__c, 'UTF-8')
            + '&scope=' + EncodingUtil.urlEncode(scopes, 'UTF-8')
            + '&redirect_uri=' + EncodingUtil.urlEncode(cfg.Redirect_URL__c, 'UTF-8')
            + '&state=' + EncodingUtil.urlEncode(state, 'UTF-8');

        return new AuthStartResponse(authorizeUrl, state);
    }
}
