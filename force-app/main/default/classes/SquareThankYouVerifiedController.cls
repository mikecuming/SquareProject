public without sharing class SquareThankYouVerifiedController {

    // Custom exception type (Apex-friendly)
    public class SquareThankYouException extends Exception {}

    public Boolean hasError { get; private set; }
    public String errorMessage { get; private set; }

    public String orderId { get; private set; }
    public String purchaseName { get; private set; }
    public String paymentStatus { get; private set; }
    public String totalDisplay { get; private set; }
    public String shippingSummary { get; private set; }
    public String token { get; private set; }       // support/debug
    public String receiptUrl { get; private set; }  // receipt link for VF

    // ✅ Initiated URL support
    public String initiatedFromUrl { get; private set; }
    public String finishUrl { get; private set; } // computed safe redirect URL

    // Track session so persist() can update it on POST
    private Id sessionId;
    private Boolean shouldPersist;          // only persist when we've computed result
    private String computedSessionStatus;   // "Paid" / "Pending"

    public SquareThankYouVerifiedController() {
        // IMPORTANT: do nothing here (no callouts, no DML).
    }

    /**
     * Called by <apex:page action="{!handle}"> on initial GET render.
     * Does: params + SOQL + callouts + computes UI fields.
     * Does NOT: DML
     */
    public PageReference handle() {
        // reset state (handle can be called multiple times)
        hasError = false;
        errorMessage = null;

        orderId = null;
        purchaseName = null;
        paymentStatus = null;
        totalDisplay = null;
        shippingSummary = null;
        receiptUrl = null;

        initiatedFromUrl = null;
        finishUrl = null;

        sessionId = null;
        shouldPersist = false;
        computedSessionStatus = null;

        try {
            Map<String, String> params = ApexPages.currentPage().getParameters();

            token = params.get('t');
            if (String.isBlank(token)) throw new SquareThankYouException('Missing session token (t).');

            orderId = firstNonBlank(params.get('orderId'), params.get('order_id'));
            if (String.isBlank(orderId)) throw new SquareThankYouException('Missing orderId from Square redirect.');

            // Load session (routes to correct Square connection + expected amount)
            Square_Checkout_Session__c session = [
                SELECT Id, Token__c, Status__c,
                       Amount_Cents__c, Currency__c, Purchase_Name__c,
                       Square_Connection__c, Square_Order_Id__c,
                       Initiated_From_Url__c
                FROM Square_Checkout_Session__c
                WHERE Token__c = :token
                LIMIT 1
            ];
            sessionId = session.Id;

            purchaseName = String.isBlank(session.Purchase_Name__c) ? 'Purchase' : session.Purchase_Name__c;

            // ✅ expose initiated URL + compute finish redirect
            initiatedFromUrl = session.Initiated_From_Url__c;
            finishUrl = initiatedFromUrl;

            // Load Square connection for this session
            Square_Connection__c conn = [
                SELECT Id, Access_Token__c, Status__c
                FROM Square_Connection__c
                WHERE Id = :session.Square_Connection__c
                LIMIT 1
            ];
            if (conn.Status__c != 'Active') throw new SquareThankYouException('Square connection is not active.');
            if (String.isBlank(conn.Access_Token__c)) throw new SquareThankYouException('Square access token missing for session.');

            Square_Config__mdt cfg = Square_Config__mdt.getInstance('default');
            if (cfg == null) throw new SquareThankYouException('Missing Square_Config__mdt default.');

            String base = (cfg.Environment__c == 'Sandbox')
                ? 'https://connect.squareupsandbox.com'
                : 'https://connect.squareup.com';

            // Retrieve Square order (includes tenders + net amount due)
            SquareOrderDetails ord = retrieveOrder(base, conn.Access_Token__c, orderId);

            // Validate expected amount/currency (optional but recommended)
            if (session.Amount_Cents__c == null || String.isBlank(session.Currency__c)) {
                throw new SquareThankYouException('Session is missing expected amount/currency.');
            }
            Integer expectedCents = Integer.valueOf(session.Amount_Cents__c);
            String expectedCurrencyCode = session.Currency__c;

            if (ord.totalAmountCents != expectedCents || ord.currencyCode != expectedCurrencyCode) {
                throw new SquareThankYouException('Order does not match expected amount/currency.');
            }

            totalDisplay = formatMoney(ord.totalAmountCents, ord.currencyCode);

            if (ord.shippingAddress != null) {
                shippingSummary = joinNonBlank(new List<String>{
                    ord.shippingAddress.line1,
                    ord.shippingAddress.locality,
                    ord.shippingAddress.state,
                    ord.shippingAddress.postalCode,
                    ord.shippingAddress.country
                }, ', ');
            }

            // Determine paid + pull receipt URL
            Boolean paidByOrder = (ord.netAmountDueCents != null && ord.netAmountDueCents == 0);

            PaymentLookupResult payInfo = lookupReceiptAndPaidFromPayments(
                base,
                conn.Access_Token__c,
                ord.paymentIds
            );

            Boolean paid = paidByOrder || payInfo.anyCompleted;
            receiptUrl = payInfo.receiptUrl;

            paymentStatus = paid ? 'PAID' : 'NOT CONFIRMED';

            // Prepare persist() details (but do NOT DML here)
            computedSessionStatus = paid ? 'Paid' : 'Pending';
            shouldPersist = true;

        } catch (Exception e) {
            hasError = true;
            errorMessage = e.getMessage();
        }

        return null;
    }

    /**
     * Called by a POST (actionFunction) AFTER the page renders.
     * This is where you do DML.
     */
    public PageReference persist() {
        try {
            if (hasError) return null;
            if (!shouldPersist) return null;
            if (sessionId == null) return null;

            // Only persist when PAID (so you don't write while "NOT CONFIRMED")
            if (paymentStatus != 'PAID') return null;

            Square_Checkout_Session__c upd = new Square_Checkout_Session__c(Id = sessionId);
            upd.Square_Order_Id__c = orderId;
            upd.Status__c = computedSessionStatus;

            // If you later add this field, you can store it:
            // upd.Receipt_Url__c = receiptUrl;

            update upd;

        } catch (Exception ignore) {
            // swallow: do not break the thank you page
        }
        return null;
    }

    // ✅ simple safe redirect helper
    // Allows:
    // - relative paths (/something)
    // - same-host absolute URLs
    private static String buildSafeFinishUrl(String initiated) {
        if (String.isBlank(initiated)) return null;

        try {
            initiated = initiated.trim();

            // allow relative
            if (initiated.startsWith('/')) return initiated;

            Url u = new Url(initiated);

            // current request host
            // NOTE: currentPage().getUrl() returns a relative URL, so use header instead
            String host = ApexPages.currentPage().getHeaders().get('Host');
            if (String.isBlank(host)) return null;

            if (u.getHost() != host) return null;

            // allow only http/https
            String proto = u.getProtocol();
            if (proto != 'http' && proto != 'https') return null;

            return initiated;
        } catch (Exception e) {
            return null;
        }
    }

    // ---------- Square callouts ----------

    private class SquareOrderDetails {
        Integer totalAmountCents;
        Integer netAmountDueCents;     // if available, 0 means fully paid
        String currencyCode;
        List<String> paymentIds;       // from order.tenders[].payment_id
        SquareAddress shippingAddress;
    }

    private class SquareAddress {
        String line1;
        String locality;
        String state;
        String postalCode;
        String country;
    }

    @TestVisible
    private static SquareOrderDetails retrieveOrder(String base, String accessToken, String orderId) {
        HttpRequest req = new HttpRequest();
        req.setMethod('GET');
        req.setEndpoint(base + '/v2/orders/' + EncodingUtil.urlEncode(orderId, 'UTF-8'));
        req.setHeader('Authorization', 'Bearer ' + accessToken);
        req.setHeader('Accept', 'application/json');

        Http http = new Http();
        HttpResponse res = http.send(req);

        if (res.getStatusCode() >= 300) {
            throw new SquareThankYouException('Failed to retrieve Square order (' + res.getStatusCode() + '): ' + res.getBody());
        }

        Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        Map<String, Object> order = (Map<String, Object>) parsed.get('order');
        if (order == null) throw new SquareThankYouException('Square response missing order.');

        Map<String, Object> totalMoney = (Map<String, Object>) order.get('total_money');
        if (totalMoney == null) throw new SquareThankYouException('Square order missing total_money.');

        SquareOrderDetails out = new SquareOrderDetails();
        out.totalAmountCents = (Integer) totalMoney.get('amount');
        out.currencyCode = (String) totalMoney.get('currency');

        // net_amount_due_money (if present)
        Map<String, Object> dueMoney = (Map<String, Object>) order.get('net_amount_due_money');
        if (dueMoney != null) {
            out.netAmountDueCents = (Integer) dueMoney.get('amount');
        }

        // Collect ALL payment_ids from tenders
        out.paymentIds = new List<String>();
        Object tendersObj = order.get('tenders');
        if (tendersObj instanceof List<Object>) {
            for (Object t : (List<Object>) tendersObj) {
                if (t instanceof Map<String, Object>) {
                    Map<String, Object> tender = (Map<String, Object>) t;
                    String pid = (String) tender.get('payment_id');
                    if (!String.isBlank(pid)) out.paymentIds.add(pid);
                }
            }
        }

        // Best-effort shipping extraction (varies by fulfillment type)
        Map<String, Object> fulfill = null;
        Object fulfillmentsObj = order.get('fulfillments');
        if (fulfillmentsObj instanceof List<Object>) {
            List<Object> fulfillments = (List<Object>) fulfillmentsObj;
            if (!fulfillments.isEmpty() && fulfillments[0] instanceof Map<String, Object>) {
                fulfill = (Map<String, Object>) fulfillments[0];
            }
        }
        if (fulfill != null) {
            Map<String, Object> shipmentDetails = (Map<String, Object>) fulfill.get('shipment_details');
            if (shipmentDetails != null) {
                Map<String, Object> recipient = (Map<String, Object>) shipmentDetails.get('recipient');
                if (recipient != null) {
                    Map<String, Object> addr = (Map<String, Object>) recipient.get('address');
                    if (addr != null) {
                        SquareAddress a = new SquareAddress();
                        a.line1 = (String) addr.get('address_line_1');
                        a.locality = (String) addr.get('locality');
                        a.state = (String) addr.get('administrative_district_level_1');
                        a.postalCode = (String) addr.get('postal_code');
                        a.country = (String) addr.get('country');
                        out.shippingAddress = a;
                    }
                }
            }
        }

        return out;
    }

    private class PaymentLookupResult {
        Boolean anyCompleted;
        String receiptUrl; // first COMPLETED receipt URL found
    }

    /**
     * Looks up payments by payment_id and returns:
     * - anyCompleted: true if any payment status == COMPLETED
     * - receiptUrl: first receipt_url found on a COMPLETED payment
     *
     * Note: 1 callout per payment_id; capped to 5.
     */
    @TestVisible
    private static PaymentLookupResult lookupReceiptAndPaidFromPayments(
        String base,
        String accessToken,
        List<String> paymentIds
    ) {
        PaymentLookupResult out = new PaymentLookupResult();
        out.anyCompleted = false;
        out.receiptUrl = null;

        if (paymentIds == null || paymentIds.isEmpty()) return out;

        Integer maxToCheck = Math.min(paymentIds.size(), 5);
        Http http = new Http();

        for (Integer i = 0; i < maxToCheck; i++) {
            String pid = paymentIds[i];
            if (String.isBlank(pid)) continue;

            HttpRequest req = new HttpRequest();
            req.setMethod('GET');
            req.setEndpoint(base + '/v2/payments/' + EncodingUtil.urlEncode(pid, 'UTF-8'));
            req.setHeader('Authorization', 'Bearer ' + accessToken);
            req.setHeader('Accept', 'application/json');

            HttpResponse res = http.send(req);

            if (res.getStatusCode() >= 300) {
                continue; // skip bad ids
            }

            Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
            Map<String, Object> payment = (Map<String, Object>) parsed.get('payment');
            if (payment == null) continue;

            String status = String.valueOf(payment.get('status'));
            if (status == 'COMPLETED') {
                out.anyCompleted = true;

                if (String.isBlank(out.receiptUrl)) {
                    String ru = (String) payment.get('receipt_url');
                    if (!String.isBlank(ru)) out.receiptUrl = ru;
                }

                if (!String.isBlank(out.receiptUrl)) break;
            }
        }

        return out;
    }

    // ---------- helpers ----------

    private static String firstNonBlank(String a, String b) {
        if (!String.isBlank(a)) return a;
        if (!String.isBlank(b)) return b;
        return null;
    }

    private static String formatMoney(Integer amountCents, String currencyCode) {
        Decimal dollars = (amountCents == null ? 0 : amountCents) / 100.0;
        return String.valueOf(dollars.setScale(2)) + ' ' + currencyCode;
    }

    private static String joinNonBlank(List<String> parts, String sep) {
        List<String> out = new List<String>();
        for (String p : parts) if (!String.isBlank(p)) out.add(p);
        return String.join(out, sep);
    }
}
