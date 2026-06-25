public without sharing class SquarePayNowController {

    public class ProductDTO {
        @AuraEnabled public String itemId;
        @AuraEnabled public String variationId;
        @AuraEnabled public String name;
        @AuraEnabled public String description;
        @AuraEnabled public Integer priceCents;
        @AuraEnabled public String currencyCode;   // ✅ renamed (was currency)
        @AuraEnabled public String imageUrl;
    }

    public class CreateLinkResponse {
        @AuraEnabled public String url;
        @AuraEnabled public String longUrl;
        @AuraEnabled public String id;
        @AuraEnabled public String sessionToken;
    }

    @AuraEnabled(cacheable=true)
    public static List<ProductDTO> getProducts(Id connectionId) {
        if (connectionId == null) {
            throw new AuraHandledException('Missing connectionId.');
        }

        Square_Config__mdt cfg = Square_Config__mdt.getInstance('default');
        if (cfg == null) throw new AuraHandledException('Missing Square_Config__mdt default.');

        Square_Connection__c conn = [
            SELECT Id, Access_Token__c, Status__c
            FROM Square_Connection__c
            WHERE Id = :connectionId
            LIMIT 1
        ];
        if (conn.Status__c != 'Active') throw new AuraHandledException('Square connection is not Active.');
        if (String.isBlank(conn.Access_Token__c)) throw new AuraHandledException('Square access token missing.');

        String base = (cfg.Environment__c == 'Sandbox')
            ? 'https://connect.squareupsandbox.com'
            : 'https://connect.squareup.com';

        // List catalog objects (ITEM + ITEM_VARIATION + IMAGE)
        HttpRequest req = new HttpRequest();
        req.setMethod('GET');
        req.setEndpoint(base + '/v2/catalog/list?types=ITEM,ITEM_VARIATION,IMAGE');
        req.setHeader('Authorization', 'Bearer ' + conn.Access_Token__c);
        req.setHeader('Accept', 'application/json');

        Http http = new Http();
        HttpResponse res = http.send(req);

        if (res.getStatusCode() >= 300) {
            throw new AuraHandledException('Square catalog list failed (' + res.getStatusCode() + '): ' + res.getBody());
        }

        Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        List<Object> objects = (List<Object>) parsed.get('objects');
        if (objects == null) return new List<ProductDTO>();

        Map<String, Map<String, Object>> itemById = new Map<String, Map<String, Object>>();
        Map<String, Map<String, Object>> variationById = new Map<String, Map<String, Object>>();
        Map<String, Map<String, Object>> imageById = new Map<String, Map<String, Object>>();

        for (Object o : objects) {
            Map<String, Object> obj = (Map<String, Object>) o;
            String typeVal = (String) obj.get('type');
            String idVal = (String) obj.get('id');

            if (typeVal == 'ITEM') itemById.put(idVal, obj);
            else if (typeVal == 'ITEM_VARIATION') variationById.put(idVal, obj);
            else if (typeVal == 'IMAGE') imageById.put(idVal, obj);
        }

        List<ProductDTO> out = new List<ProductDTO>();

        for (String varId : variationById.keySet()) {
            Map<String, Object> vObj = variationById.get(varId);
            Map<String, Object> vData = (Map<String, Object>) vObj.get('item_variation_data');
            if (vData == null) continue;

            String itemId = (String) vData.get('item_id');
            if (String.isBlank(itemId) || !itemById.containsKey(itemId)) continue;

            Map<String, Object> iObj = itemById.get(itemId);
            Map<String, Object> iData = (Map<String, Object>) iObj.get('item_data');
            if (iData == null) continue;

            // price
            Integer amount = null;
            String currencyCode = null;

            Map<String, Object> priceMoney = (Map<String, Object>) vData.get('price_money');
            if (priceMoney != null) {
                amount = (Integer) priceMoney.get('amount');
                currencyCode = (String) priceMoney.get('currency');
            }
            if (amount == null || amount <= 0) continue;

            ProductDTO dto = new ProductDTO();
            dto.itemId = itemId;
            dto.variationId = varId;

            String itemName = (String) iData.get('name');
            String varName = (String) vData.get('name');
            dto.name = String.isBlank(varName) ? itemName : (itemName + ' — ' + varName);

            dto.description = (String) iData.get('description');
            dto.priceCents = amount;
            dto.currencyCode = currencyCode;

            // image
            dto.imageUrl = null;
            Object imageIdsObj = iData.get('image_ids');
            if (imageIdsObj instanceof List<Object>) {
                List<Object> imageIds = (List<Object>) imageIdsObj;
                if (!imageIds.isEmpty()) {
                    String imgId = (String) imageIds[0];
                    Map<String, Object> imgObj = imageById.get(imgId);
                    if (imgObj != null) {
                        Map<String, Object> imgData = (Map<String, Object>) imgObj.get('image_data');
                        if (imgData != null) dto.imageUrl = (String) imgData.get('url');
                    }
                }
            }

            out.add(dto);
        }

        // Optional simple sort by name (safe, small lists)
        sortProductsByName(out);

        return out;
    }

    // Very simple (O(n^2)) sort to avoid Comparator issues with DTO lists
    private static void sortProductsByName(List<ProductDTO> listIn) {
        if (listIn == null || listIn.size() < 2) return;

        for (Integer i = 0; i < listIn.size() - 1; i++) {
            Integer best = i;
            for (Integer j = i + 1; j < listIn.size(); j++) {
                String a = String.valueOf(listIn[best].name).toLowerCase();
                String b = String.valueOf(listIn[j].name).toLowerCase();
                if (b < a) best = j;
            }
            if (best != i) {
                ProductDTO tmp = listIn[i];
                listIn[i] = listIn[best];
                listIn[best] = tmp;
            }
        }
    }

    @AuraEnabled
    public static CreateLinkResponse createPaymentLink(
        Id connectionId,
        String variationId,
        Integer quantity,
        String buyerName,
        String buyerEmail,
        String returnOrigin,        // window.location.origin
        String initiatedFromUrl     // window.location.href
    ) {
        // Basic validation (leave commented if you want)
        // if (quantity == null || quantity <= 0) {
        //     throw new AuraHandledException('Quantity must be greater than 0.');
        // }

        if (connectionId == null) throw new AuraHandledException('Missing connectionId.');
        if (String.isBlank(variationId)) throw new AuraHandledException('Missing variationId.');
        if (quantity == null || quantity <= 0) quantity = 1;

        Square_Config__mdt cfg = Square_Config__mdt.getInstance('default');
        if (cfg == null) throw new AuraHandledException('Missing Square_Config__mdt default.');

        Square_Connection__c conn = [
            SELECT Id, Access_Token__c, Status__c
            FROM Square_Connection__c
            WHERE Id = :connectionId
            LIMIT 1
        ];
        if (conn.Status__c != 'Active') throw new AuraHandledException('Square connection is not Active.');
        if (String.isBlank(conn.Access_Token__c)) throw new AuraHandledException('Square access token missing.');

        String base = (cfg.Environment__c == 'Sandbox')
            ? 'https://connect.squareupsandbox.com'
            : 'https://connect.squareup.com';

        String locationId = fetchActiveLocationId(base, conn.Access_Token__c);
        if (String.isBlank(locationId)) throw new AuraHandledException('Could not determine Square location_id.');

        VariationInfo vi = getVariationInfo(base, conn.Access_Token__c, variationId);

        String idempotencyKey = String.valueOf(System.UUID.randomUUID());
        String token = String.valueOf(System.UUID.randomUUID()).replace('-', '');

        String thankYouUrl = buildThankYouUrl(returnOrigin, token);

        Integer totalCents = vi.priceCents * quantity;

        Map<String, Object> payload = new Map<String, Object>{
            'idempotency_key' => idempotencyKey,
            'quick_pay' => new Map<String, Object>{
                'name' => vi.displayName,
                'price_money' => new Map<String, Object>{
                    'amount' => totalCents,
                    'currency' => vi.currencyCode
                },
                'location_id' => locationId
            },
            'checkout_options' => new Map<String, Object>{
                'redirect_url' => thankYouUrl,
                'ask_for_shipping_address' => false
            }
        };

        if (!String.isBlank(buyerEmail)) {
            payload.put('pre_populated_data', new Map<String, Object>{
                'buyer_email' => buyerEmail
            });
        }

        payload.put(
            'payment_note',
            String.isBlank(buyerName) ? vi.displayName : (vi.displayName + ' — ' + buyerName)
        );

        // Callout first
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

        // DML after callout
        Square_Checkout_Session__c session = new Square_Checkout_Session__c();
        session.Token__c = token;
        session.Status__c = 'Pending';
        session.Square_Connection__c = conn.Id;

        session.Amount_Cents__c = totalCents;
        session.Currency__c = vi.currencyCode;
        session.Purchase_Name__c = vi.displayName;

        session.Buyer_Name__c = buyerName;
        session.Buyer_Email__c = buyerEmail;

        session.Idempotency_Key__c = idempotencyKey;
        session.Square_Payment_Link_Id__c = (String) pl.get('id');

        session.Initiated_From_Url__c = initiatedFromUrl;

        insert session;

        CreateLinkResponse out = new CreateLinkResponse();
        out.id = (String) pl.get('id');
        out.url = (String) pl.get('url');
        out.longUrl = (String) pl.get('long_url');
        out.sessionToken = token;
        return out;
    }

    // ---- helper classes/methods ----

    private class VariationInfo {
        Integer priceCents;
        String currencyCode;
        String displayName;
    }

    private static VariationInfo getVariationInfo(String base, String accessToken, String variationId) {
        HttpRequest req = new HttpRequest();
        req.setMethod('GET');
        req.setEndpoint(base + '/v2/catalog/object/' + EncodingUtil.urlEncode(variationId, 'UTF-8') + '?include_related_objects=true');
        req.setHeader('Authorization', 'Bearer ' + accessToken);
        req.setHeader('Accept', 'application/json');

        Http http = new Http();
        HttpResponse res = http.send(req);

        if (res.getStatusCode() >= 300) {
            throw new AuraHandledException('Failed to load Square variation (' + res.getStatusCode() + '): ' + res.getBody());
        }

        Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        Map<String, Object> obj = (Map<String, Object>) parsed.get('object');
        if (obj == null) throw new AuraHandledException('Square response missing variation object.');

        Map<String, Object> vData = (Map<String, Object>) obj.get('item_variation_data');
        if (vData == null) throw new AuraHandledException('Square variation missing item_variation_data.');

        Map<String, Object> priceMoney = (Map<String, Object>) vData.get('price_money');
        if (priceMoney == null) throw new AuraHandledException('Square variation missing price_money.');

        Integer amount = (Integer) priceMoney.get('amount');
        String currencyCode = (String) priceMoney.get('currency');

        String varName = (String) vData.get('name');
        String display = String.isBlank(varName) ? 'Purchase' : varName;

        Object relatedObj = parsed.get('related_objects');
        if (relatedObj instanceof List<Object>) {
            for (Object ro : (List<Object>) relatedObj) {
                Map<String, Object> r = (Map<String, Object>) ro;
                if ((String) r.get('type') == 'ITEM') {
                    Map<String, Object> iData = (Map<String, Object>) r.get('item_data');
                    if (iData != null) {
                        String itemName = (String) iData.get('name');
                        if (!String.isBlank(itemName)) {
                            display = String.isBlank(varName) ? itemName : (itemName + ' — ' + varName);
                        }
                    }
                    break;
                }
            }
        }

        VariationInfo vi = new VariationInfo();
        vi.priceCents = amount;
        vi.currencyCode = currencyCode;
        vi.displayName = display;
        return vi;
    }

    private static String buildThankYouUrl(String returnOrigin, String token) {
        if (String.isBlank(returnOrigin)) throw new AuraHandledException('Missing returnOrigin.');

        String baseReturn = returnOrigin.trim();
        if (baseReturn.endsWith('/')) baseReturn = baseReturn.left(baseReturn.length() - 1);

        try {
            Url u = new Url(baseReturn);
            if (!String.isBlank(u.getHost()) && !String.isBlank(u.getProtocol())) {
                baseReturn = u.getProtocol() + '://' + u.getHost();
            }
        } catch (Exception ignore) {}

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
            if (String.valueOf(loc.get('status')) == 'ACTIVE') return (String) loc.get('id');
        }

        Map<String, Object> first = (Map<String, Object>) locations[0];
        return (String) first.get('id');
    }
}
