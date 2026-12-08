/**
 * Controller for the sendPaymentLink and refreshPaymentLink LWCs.
 */
public with sharing class PaymentLinkController {
    public class InitData {
        @AuraEnabled
        public String opportunityName;
        @AuraEnabled
        public Decimal amount;
        @AuraEnabled
        public String customerName;
        @AuraEnabled
        public String customerEmail;
        @AuraEnabled
        public String customerPhone;
        @AuraEnabled
        public Integer defaultExpiryDays;
        @AuraEnabled
        public Payment_Link__c activeLink;
    }

    @AuraEnabled
    public static InitData getInitData(Id opportunityId) {
        try {
            Opportunity opp = [SELECT Id, Name, Amount FROM Opportunity WHERE Id = :opportunityId];
            InitData d = new InitData();
            d.opportunityName = opp.Name;
            d.amount = opp.Amount;
            d.defaultExpiryDays = RazorpayConfig.defaultExpiryDays();
            d.activeLink = RazorpayService.getActiveLink(opportunityId);

            List<OpportunityContactRole> roles = [
                SELECT Contact.Name, Contact.Email, Contact.MobilePhone, Contact.Phone, IsPrimary
                FROM OpportunityContactRole
                WHERE OpportunityId = :opportunityId
                ORDER BY IsPrimary DESC, CreatedDate ASC
                LIMIT 1
            ];
            if (!roles.isEmpty()) {
                Contact c = roles[0].Contact;
                d.customerName = c.Name;
                d.customerEmail = c.Email;
                d.customerPhone = String.isNotBlank(c.MobilePhone) ? c.MobilePhone : c.Phone;
            }
            return d;
        } catch (Exception e) {
            throw toAura(e);
        }
    }

    @AuraEnabled
    public static Payment_Link__c createLink(String requestJson) {
        try {
            RazorpayService.LinkRequest req = (RazorpayService.LinkRequest) JSON.deserialize(requestJson, RazorpayService.LinkRequest.class);
            return RazorpayService.createPaymentLink(req);
        } catch (Exception e) {
            throw toAura(e);
        }
    }

    @AuraEnabled
    public static Payment_Link__c cancelLink(Id paymentLinkId) {
        try {
            return RazorpayService.cancelPaymentLink(paymentLinkId);
        } catch (Exception e) {
            throw toAura(e);
        }
    }

    @AuraEnabled
    public static Payment_Link__c refreshLink(Id paymentLinkId) {
        try {
            return RazorpayService.refreshStatus(paymentLinkId);
        } catch (Exception e) {
            throw toAura(e);
        }
    }

    private static AuraHandledException toAura(Exception e) {
        String msg = e instanceof RazorpayService.RazorpayException ? e.getMessage() : 'Something went wrong: ' + e.getMessage();
        if (e instanceof DmlException) {
            msg = 'Could not save: ' + ((DmlException) e).getDmlMessage(0);
        }
        AuraHandledException ae = new AuraHandledException(msg);
        ae.setMessage(msg);
        return ae;
    }
}
