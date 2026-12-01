HttpRequest req = new HttpRequest();
req.setEndpoint('callout:LinkedIn/v2/userinfo');
req.setMethod('GET');
req.setTimeout(20000);
HttpResponse res = new Http().send(req);
System.debug('LI_STATUS=' + res.getStatusCode());
if (res.getStatusCode() == 200) {
    Map<String, Object> b = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
    System.debug('LI_NAME=' + b.get('name') + ' | HAS_SUB=' + (b.get('sub') != null));
} else {
    System.debug('LI_BODY=' + res.getBody().left(500));
}
