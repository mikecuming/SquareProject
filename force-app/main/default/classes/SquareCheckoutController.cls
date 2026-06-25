public without sharing class SquareCheckoutController {

    public class CreateLinkResponse {
        @AuraEnabled public String url;
        @AuraEnabled public String longUrl;
        @AuraEnabled public String id;
        @AuraEnabled public String sessionToken;
    }

    @AuraEnabled
    public static CreateLinkResponse createDonationLink(
        Integer amountCents,
        String currencyCode,
        String donorName,
        String donorEmail,
        String returnUrl,          // expected: window.location.origin
        String initiatedFromUrl    // expected: window.location.href (start page)
    ) {
        // Basic validation (recommend re-enabling)
        // if (amountCents == null || amountCents <= 0) {
        //     throw new AuraHandledException('Amount must be greater than 0.');
        // }

        if (String.isBlank(currencyCode)) currencyCode = 'AUD';

        Square_Config__mdt cfg = Square_Config__mdt.getInstance('default');
        if (cfg == null) throw new AuraHandledException('Missing Square_Config__mdt default.');

        // Pick connection (TODO: route per product/type/account)
        Square_Connection__c conn = [
            SELECT Id, Access_Token__c, Status__c
            FROM Square_Connection__c
            WHERE Status__c = 'Active'
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];
        if (String.isBlank(conn.Access_Token__c)) throw new AuraHandledException('Square access token missing.');

        String base = (cfg.Environment__c == 'Sandbox')
            ? 'https://connect.squareupsandbox.com'
            : 'https://connect.squareup.com';

        // Location (callout)
        String locationId = fetchActiveLocationId(base, conn.Access_Token__c);
        if (String.isBlank(locationId)) throw new AuraHandledException('Could not determine Square location_id.');

        // Keys (no DML yet)
        String idempotencyKey = String.valueOf(System.UUID.randomUUID());
        String token = String.valueOf(System.UUID.randomUUID()).replace('-', ''); // 32 chars

        // Redirect back to VF page on the same origin
        String thankYouUrl = buildThankYouUrl(returnUrl, token);

        // Build Square payload
        Map<String, Object> payload = new Map<String, Object>{
            'idempotency_key' => idempotencyKey,
            'quick_pay' => new Map<String, Object>{
                'name' => 'Donation',
                'price_money' => new Map<String, Object>{
                    'amount' => amountCents,
                    'currency' => currencyCode
                },
                'location_id' => locationId
            },
            'checkout_options' => new Map<String, Object>{
                'redirect_url' => thankYouUrl,
                'ask_for_shipping_address' => false
            }
        };

        if (!String.isBlank(donorEmail)) {
            payload.put('pre_populated_data', new Map<String, Object>{
                'buyer_email' => donorEmail
            });
        }

        payload.put(
            'payment_note',
            String.isBlank(donorName) ? 'Donation' : ('Donation from ' + donorName)
        );

        // ✅ Callout FIRST (before any DML)
        HttpRequest req = new HttpRequest();
        req.setMethod('POST');
        req.setEndpoint(base + '/v2/online-checkout/payment-links');
        req.setHeader('Content-Type', 'application/json');
        req.setHeader('Authorization', 'Bearer ' + conn.Access_Token__c);
        req.setHeader('Accept', 'application/json');
        req.setBody(JSON.serialize(payload));

        Http http = new Http();
        HttpResponse res = http.send(req);

        if (res.getStatusCode() >= 300) {
            throw new AuraHandledException('Square create link failed (' + res.getStatusCode() + '): ' + res.getBody());
        }

        Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        Map<String, Object> pl = (Map<String, Object>) parsed.get('payment_link');
        if (pl == null) throw new AuraHandledException('Square response missing payment_link.');

        // ✅ Now DML is safe (after callout)
        Square_Checkout_Session__c session = new Square_Checkout_Session__c();
        session.Token__c = token;
        session.Status__c = 'Pending';
        session.Square_Connection__c = conn.Id;
        session.Amount_Cents__c = amountCents;
        session.Currency__c = currencyCode;
        session.Purchase_Name__c = 'Donation';
        session.Buyer_Name__c = donorName;
        session.Buyer_Email__c = donorEmail;
        session.Idempotency_Key__c = idempotencyKey;
        session.Square_Payment_Link_Id__c = (String) pl.get('id');

        // ✅ store where user started
        session.Initiated_From_Url__c = initiatedFromUrl;

        insert session;

        CreateLinkResponse out = new CreateLinkResponse();
        out.id = (String) pl.get('id');
        out.url = (String) pl.get('url');
        out.longUrl = (String) pl.get('long_url');
        out.sessionToken = token;
        return out;
    }

    // Builds https://<origin>/apex/SquareThankYou?t=<token>
    private static String buildThankYouUrl(String returnUrl, String token) {
        if (String.isBlank(returnUrl)) {
            throw new AuraHandledException('Missing returnUrl (expected window.location.origin).');
        }

        String baseReturn = returnUrl.trim();
        if (baseReturn.endsWith('/')) {
            baseReturn = baseReturn.left(baseReturn.length() - 1);
        }

        // If someone accidentally passes a path, try to reduce it to origin
        try {
            Url u = new Url(baseReturn);
            if (!String.isBlank(u.getHost()) && !String.isBlank(u.getProtocol())) {
                baseReturn = u.getProtocol() + '://' + u.getHost();
            }
        } catch (Exception ignore) {
            // keep as-is
        }

        return baseReturn + '/apex/SquareThankYou?t=' + EncodingUtil.urlEncode(token, 'UTF-8');
    }

    private static String fetchActiveLocationId(String base, String accessToken) {
        HttpRequest req = new HttpRequest();
        req.setMethod('GET');
        req.setEndpoint(base + '/v2/locations');
        req.setHeader('Authorization', 'Bearer ' + accessToken);
        req.setHeader('Accept', 'application/json');

        Http http = new Http();
        HttpResponse res = http.send(req);

        if (res.getStatusCode() >= 300) return null;

        Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        List<Object> locations = (List<Object>) parsed.get('locations');
        if (locations == null || locations.isEmpty()) return null;

        for (Object o : locations) {
            Map<String, Object> loc = (Map<String, Object>) o;
            if (String.valueOf(loc.get('status')) == 'ACTIVE') {
                return (String) loc.get('id');
            }
        }

        Map<String, Object> first = (Map<String, Object>) locations[0];
        return (String) first.get('id');
    }
}
