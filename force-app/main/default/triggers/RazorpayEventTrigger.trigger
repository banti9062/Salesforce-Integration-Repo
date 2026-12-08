trigger RazorpayEventTrigger on Razorpay_Event__e(after insert) {
    RazorpayEventHandler.handle(Trigger.new);
}
