public with sharing class SquareOAuthCallback {

    // ===== VF-bindable debug data =====
    public class NameValue {
        public String name { get; set; }
        public String value { get; set; }
        public NameValue(String n, String v) { name = n; value = v; }
    }

    private Boolean debugModeFlag = false; // FORCE DEBUG MODE (change back later)
    private List<NameValue> headersList = new List<NameValue>();
    private List<NameValue> paramsList  = new List<NameValue>();
    private String returnUrlForUi;

    public Boolean getDebugMode() { return debugModeFlag; }
    public List<NameValue> getHeaders() { return headersList; }
    public List<NameValue> getParams() { return paramsList; }
    public Boolean getHasReturnUrl() { return !String.isBlank(returnUrlForUi); }
    public String getReturnUrl() { return returnUrlForUi; }

    private static Datetime parseIsoZ(String iso) {
        if (String.isBlank(iso)) return null;
        String s = iso.replace('T', ' ');
        if (s.endsWith('Z')) s = s.substring(0, s.length() - 1);
        return Datetime.valueOfGmt(s);
    }

private static String safeReturnUrl(String returnUrl) {
    if (String.isBlank(returnUrl)) return '/lightning/page/home';

    // already relative and safe
    if (returnUrl.startsWith('/lightning')) return returnUrl;

    // if absolute and contains /lightning, strip to relative (more reliable than absolute redirects)
    Integer idx = returnUrl.indexOf('/lightning');
    if (idx > -1) {
        return returnUrl.substring(idx); // returns "/lightning/..."
    }

    return '/lightning/page/home';
}


    private void collectRequestInfo() {
        paramsList.clear();
        Map<String, String> qp = ApexPages.currentPage().getParameters();
        for (String k : qp.keySet()) {
            paramsList.add(new NameValue(k, qp.get(k)));
        }

        headersList.clear();
        Map<String, String> hs = ApexPages.currentPage().getHeaders();
        for (String k : hs.keySet()) {
            headersList.add(new NameValue(k, hs.get(k)));
        }
    }

    private PageReference debugOrRedirect(String url) {
        // In debug mode, NEVER redirect automatically.
        if (debugModeFlag) return null;

        PageReference pr = new PageReference(url);
        pr.setRedirect(true);
        return pr;
    }

    public PageReference continueRedirect() {
        if (String.isBlank(returnUrlForUi)) return null;
        PageReference pr = new PageReference(returnUrlForUi);
        pr.setRedirect(true);
        return pr;
    }

    public PageReference handle() {
        collectRequestInfo();

        String code  = ApexPages.currentPage().getParameters().get('code');
        String state = ApexPages.currentPage().getParameters().get('state');
        System.debug('SquareOAuthCallback state=' + state + ' code? ' + (code != null));

        // IMPORTANT: do NOT redirect to home when missing params; just show the VF debug page
        if (String.isBlank(code) || String.isBlank(state)) {
            returnUrlForUi = null; // no continue target
            ApexPages.addMessage(new ApexPages.Message(
                ApexPages.Severity.ERROR,
                'Missing code or state. If the callback URL contains "#", Salesforce will not receive them. ' +
                'Fix authorize URL to use response_type=code so params come in "?".'
            ));
            return null; // stay on VF page
        }

        Square_OAuth_State__c st;
        try {
            st = [
                SELECT Id, State__c, Expires_At__c, Return_Url__c, CreatedById
                FROM Square_OAuth_State__c
                WHERE State__c = :state
                LIMIT 1
            ];
        } catch (Exception e) {
            returnUrlForUi = null;
            ApexPages.addMessage(new ApexPages.Message(ApexPages.Severity.ERROR, 'State lookup failed for state=' + state));
            return null; // stay on VF page
        }
        system.debug(st.Return_Url__c);
        returnUrlForUi = safeReturnUrl(st.Return_Url__c);

        if (st.Expires_At__c != null && st.Expires_At__c < System.now()) {
            // keep record? you can delete, but for debugging it may be useful to keep. I'll delete as you did.
            delete st;
            ApexPages.addMessage(new ApexPages.Message(ApexPages.Severity.ERROR, 'OAuth state expired.'));
            return null; // stay on VF page
        }

        Square_Config__mdt cfg = Square_Config__mdt.getInstance('default');
        if (cfg == null) {
            ApexPages.addMessage(new ApexPages.Message(ApexPages.Severity.ERROR, 'Missing Square_Config__mdt default.'));
            return null;
        }
        if (String.isBlank(cfg.Redirect_URL__c)) {
            ApexPages.addMessage(new ApexPages.Message(ApexPages.Severity.ERROR, 'Square Redirect URL missing in metadata.'));
            return null;
        }

        String base = (cfg.Environment__c == 'Sandbox')
            ? 'https://connect.squareupsandbox.com'
            : 'https://connect.squareup.com';

        // ---- Token exchange ----
        HttpRequest h = new HttpRequest();
        h.setMethod('POST');
        h.setEndpoint(base + '/oauth2/token');
        h.setHeader('Content-Type', 'application/json');

        Map<String,Object> body = new Map<String,Object>{
            'client_id'     => cfg.Square_Client_Id__c,
            'client_secret' => cfg.Square_Client_Secret__c,
            'code'          => code,
            'grant_type'    => 'authorization_code',
            'redirect_uri'  => cfg.Redirect_URL__c
        };
        h.setBody(JSON.serialize(body));

        Http http = new Http();
        HttpResponse hr;
        try {
            hr = http.send(h);
        } catch (Exception ex) {
            ApexPages.addMessage(new ApexPages.Message(ApexPages.Severity.ERROR, 'Token callout failed: ' + ex.getMessage()));
            return null;
        }

        if (hr.getStatusCode() >= 300) {
            ApexPages.addMessage(new ApexPages.Message(
                ApexPages.Severity.ERROR,
                'Token exchange failed (' + hr.getStatusCode() + '): ' + hr.getBody()
            ));
            return null;
        }

        Map<String,Object> tok = (Map<String,Object>) JSON.deserializeUntyped(hr.getBody());

        String accessToken  = (String) tok.get('access_token');
        String refreshToken = (String) tok.get('refresh_token');
        String merchantId   = (String) tok.get('merchant_id');
        String expiresAtStr = (String) tok.get('expires_at');

        // Merchant name fetch (optional)
        String merchantName = fetchMerchantName(base, accessToken, merchantId);

        // scopes
        String scopesStr;
        Object scopesObj = tok.get('scopes');
        if (scopesObj instanceof List<Object>) {
            List<Object> scopes = (List<Object>) scopesObj;
            List<String> s = new List<String>();
            for (Object o : scopes) s.add(String.valueOf(o));
            scopesStr = String.join(s, ' ');
        } else if (scopesObj != null) {
            scopesStr = String.valueOf(scopesObj);
        }

        // ---- Prevent duplicates: update existing connection for this merchant ----
        Square_Connection__c conn;
        List<Square_Connection__c> existing = [
            SELECT Id, OwnerId
            FROM Square_Connection__c
            WHERE Merchant_Id__c = :merchantId
            LIMIT 1
        ];

        if (!existing.isEmpty()) {
            conn = existing[0]; // update same record
        } else {
            conn = new Square_Connection__c();
            conn.OwnerId = st.CreatedById;
            conn.Merchant_Id__c = merchantId;
        }

        conn.Merchant_Name__c  = merchantName;
        conn.Access_Token__c   = accessToken;
        conn.Refresh_Token__c  = refreshToken;
        conn.Expires_At__c     = parseIsoZ(expiresAtStr);
        conn.Scopes__c         = scopesStr;
        conn.Status__c         = 'Active';

        upsert conn; // if you make Merchant_Id__c external id, switch to: upsert conn Merchant_Id__c;

        // delete state after success
        delete st;

        ApexPages.addMessage(new ApexPages.Message(ApexPages.Severity.CONFIRM, 'Square connected for merchant ' + merchantId + '.'));

        // stay on VF page in debug; user can click Continue to go back
        return debugOrRedirect(returnUrlForUi);
    }

    private static String fetchMerchantName(String base, String accessToken, String merchantId) {
        if (String.isBlank(accessToken) || String.isBlank(merchantId)) return null;

        HttpRequest req = new HttpRequest();
        req.setMethod('GET');
        req.setEndpoint(base + '/v2/merchants/' + EncodingUtil.urlEncode(merchantId, 'UTF-8'));
        req.setHeader('Authorization', 'Bearer ' + accessToken);
        req.setHeader('Accept', 'application/json');

        Http http = new Http();
        HttpResponse res = http.send(req);

        if (res.getStatusCode() >= 300) return null;

        Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        Map<String, Object> merchant = (Map<String, Object>) parsed.get('merchant');
        if (merchant == null) return null;

        return (String) merchant.get('business_name');
    }
}
