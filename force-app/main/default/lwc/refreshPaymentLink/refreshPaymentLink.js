import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import refreshLink from '@salesforce/apex/PaymentLinkController.refreshLink';

export default class RefreshPaymentLink extends LightningElement {
    _recordId;
    _started = false;
    isLoading = true;
    errorMessage;
    link;

    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        this._recordId = value;
        if (value && !this._started) {
            this._started = true;
            this.refresh();
        }
    }

    async refresh() {
        this.isLoading = true;
        this.errorMessage = undefined;
        try {
            this.link = await refreshLink({ paymentLinkId: this._recordId });
            notifyRecordUpdateAvailable([{ recordId: this._recordId }]);
            if (this.link && this.link.Opportunity__c) {
                notifyRecordUpdateAvailable([{ recordId: this.link.Opportunity__c }]);
            }
        } catch (e) {
            this.errorMessage = (e && e.body && e.body.message) || (e && e.message) || 'Unknown error';
        } finally {
            this.isLoading = false;
        }
    }

    handleClose() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }
}
