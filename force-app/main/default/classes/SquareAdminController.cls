public with sharing class SquareAdminController {

    public class SetupStatusDTO {
        @AuraEnabled public Boolean hasSquareConfig;
        @AuraEnabled public String environment;

        @AuraEnabled public Boolean hasClientId;
        @AuraEnabled public Boolean hasClientSecret;
        @AuraEnabled public Boolean hasRedirectUrl;

        @AuraEnabled public String clientIdValue;
        @AuraEnabled public String redirectUrlValue;

        // Computed helper for copy/paste (VF callback)
        @AuraEnabled public String expectedRedirectUrl;
        @AuraEnabled public String squareConfigRecordId;
@AuraEnabled public String squareConfigSetupUrl;


        @AuraEnabled public List<String> warnings = new List<String>();
    }

    public class ConnectionDTO {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String merchantName;
        @AuraEnabled public String merchantId;
        @AuraEnabled public String status;
        @AuraEnabled public Datetime expiresAt;
        @AuraEnabled public String scopes;
    }

    @AuraEnabled
    public static SetupStatusDTO getSetupStatus() {
        SetupStatusDTO dto = new SetupStatusDTO();

        // VF callback URL (safe for session/cookie issues)
        dto.expectedRedirectUrl =
            URL.getOrgDomainUrl().toExternalForm() + '/apex/SquareOAuthCallback';

        Square_Config__mdt cfg = Square_Config__mdt.getInstance('default');
        dto.hasSquareConfig = (cfg != null);

        if (cfg == null) {
            dto.warnings.add('Missing Square_Config__mdt record named "default".');
            return dto;
        }

        dto.environment = cfg.Environment__c;

        dto.clientIdValue = cfg.Square_Client_Id__c;
        dto.redirectUrlValue = cfg.Redirect_URL__c;
   dto.squareConfigRecordId = cfg.Id;

    // Setup "Manage Records" page deep link (same style as your URL)
    dto.squareConfigSetupUrl =
        '/lightning/setup/CustomMetadata/page?address=%2F' + cfg.Id;
        dto.hasClientId = !String.isBlank(cfg.Square_Client_Id__c);
        dto.hasClientSecret = !String.isBlank(cfg.Square_Client_Secret__c);
        dto.hasRedirectUrl = !String.isBlank(cfg.Redirect_URL__c);

        if (!dto.hasClientId) dto.warnings.add('Square Client Id is missing in metadata.');
        if (!dto.hasClientSecret) dto.warnings.add('Square Client Secret is missing in metadata.');
        if (!dto.hasRedirectUrl) dto.warnings.add('Square Redirect URL is missing in metadata.');

        if (String.isBlank(dto.environment)) {
            dto.warnings.add('Environment__c is blank (expected "Sandbox" or "Production").');
        } else if (dto.environment != 'Sandbox' && dto.environment != 'Production') {
            dto.warnings.add('Environment__c is "' + dto.environment + '" (expected "Sandbox" or "Production").');
        }

        if (!String.isBlank(dto.redirectUrlValue) && dto.redirectUrlValue != dto.expectedRedirectUrl) {
            dto.warnings.add('Redirect URL in metadata does not match Expected Redirect URL.');
        }

        return dto;
    }

    @AuraEnabled
    public static List<ConnectionDTO> getConnections() {
        List<ConnectionDTO> out = new List<ConnectionDTO>();

        for (Square_Connection__c c : [
            SELECT Id, Name, Merchant_Name__c, Merchant_Id__c, Status__c, Expires_At__c, Scopes__c
            FROM Square_Connection__c
            ORDER BY CreatedDate DESC
        ]) {
            ConnectionDTO dto = new ConnectionDTO();
            dto.id = c.Id;
            dto.name = c.Name;
            dto.merchantName = c.Merchant_Name__c;
            dto.merchantId = c.Merchant_Id__c;
            dto.status = c.Status__c;
            dto.expiresAt = c.Expires_At__c;
            dto.scopes = c.Scopes__c;
            out.add(dto);
        }
        return out;
    }

    @AuraEnabled
    public static String startOAuth(String returnUrl) {
        SquareOAuthService.AuthStartResponse resp = SquareOAuthService.getAuthorizeUrl(returnUrl);
        return resp.authorizeUrl;
    }

   @AuraEnabled
public static void removeConnection(Id connectionId) {
    // Revoke in Square + clear tokens/status (your existing method)
    revokeConnection(connectionId);

    // Delete local record
    delete [SELECT Id FROM Square_Connection__c WHERE Id = :connectionId LIMIT 1];
}


    @AuraEnabled
    public static void revokeConnection(Id connectionId) {
        Square_Connection__c c = [
            SELECT Id, Access_Token__c, Refresh_Token__c, Expires_At__c, Status__c
            FROM Square_Connection__c
            WHERE Id = :connectionId
            LIMIT 1
        ];

        if (String.isBlank(c.Access_Token__c)) {
            c.Status__c = 'Revoked';
            c.Refresh_Token__c = null;
            c.Expires_At__c = null;
            update c;
            return;
        }

        Square_Config__mdt cfg = Square_Config__mdt.getInstance('default');
        if (cfg == null) throw new AuraHandledException('Missing Square config metadata (record "default").');
        if (String.isBlank(cfg.Square_Client_Id__c) || String.isBlank(cfg.Square_Client_Secret__c)) {
            throw new AuraHandledException('Square client id/secret missing in metadata.');
        }

        String base = (cfg.Environment__c == 'Sandbox')
    ? 'https://connect.squareupsandbox.com'
    : 'https://connect.squareup.com';

HttpRequest h = new HttpRequest();
h.setMethod('POST');
h.setEndpoint(base + '/oauth2/revoke');
h.setHeader('Content-Type', 'application/json');

// ✅ REQUIRED by Square for /oauth2/revoke
h.setHeader('Authorization', 'Client ' + cfg.Square_Client_Secret__c);

// (Optional but fine to include)
h.setHeader('Accept', 'application/json');

// ✅ Square expects client_id + access_token (or merchant_id)
Map<String,Object> body = new Map<String,Object>{
    'client_id' => cfg.Square_Client_Id__c,
    'access_token' => c.Access_Token__c,
    'revoke_only_access_token' => false
};
h.setBody(JSON.serialize(body));

Http http = new Http();
HttpResponse hr = http.send(h);

if (hr.getStatusCode() >= 300) {
    String msg = 'Square revoke failed. Status=' + hr.getStatus()
        + ' Code=' + hr.getStatusCode()
        + ' Body=' + hr.getBody();
    throw new AuraHandledException(msg);
}


        c.Status__c = 'Revoked';
        c.Access_Token__c = null;
        c.Refresh_Token__c = null;
        c.Expires_At__c = null;
        update c;
    }
}
