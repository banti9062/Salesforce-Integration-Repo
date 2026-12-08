import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import LightningConfirm from 'lightning/confirm';
import getInitData from '@salesforce/apex/PaymentLinkController.getInitData';
import createLink from '@salesforce/apex/PaymentLinkController.createLink';
import cancelLink from '@salesforce/apex/PaymentLinkController.cancelLink';

export default class SendPaymentLink extends LightningElement {
    _recordId;
    _loaded = false;

    isLoading = true;
    isSaving = false;
    errorMessage;
    opportunityName;
    activeLink;
    createdLink;

    form = {
        amount: null,
        customerName: '',
        customerEmail: '',
        customerPhone: '',
        description: '',
        expiryDays: 7,
        notifySms: true,
        notifyEmail: true,
        acceptPartial: false
    };

    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        this._recordId = value;
        if (value && !this._loaded) {
            this._loaded = true;
            this.load();
        }
    }

    async load() {
        this.isLoading = true;
        this.errorMessage = undefined;
        try {
            const d = await getInitData({ opportunityId: this._recordId });
            this.opportunityName = d.opportunityName;
            this.activeLink = d.activeLink;
            this.form = {
                ...this.form,
                amount: d.amount,
                customerName: d.customerName || '',
                customerEmail: d.customerEmail || '',
                customerPhone: d.customerPhone || '',
                description: d.opportunityName ? `Payment for ${d.opportunityName}` : '',
                expiryDays: d.defaultExpiryDays || 7
            };
        } catch (e) {
            this.errorMessage = this.reduceError(e);
        } finally {
            this.isLoading = false;
        }
    }

    get showForm() {
        return !this.isLoading && !this.activeLink && !this.createdLink;
    }
    get showActive() {
        return !this.isLoading && this.activeLink && !this.createdLink;
    }
    get showCreated() {
        return !this.isLoading && !!this.createdLink;
    }
    get submitDisabled() {
        return this.isSaving;
    }

    handleChange(event) {
        const field = event.target.dataset.field;
        const value = event.target.type === 'checkbox' || event.target.type === 'toggle' ? event.target.checked : event.target.value;
        this.form = { ...this.form, [field]: value };
    }

    async handleSubmit() {
        const inputs = [...this.template.querySelectorAll('lightning-input, lightning-textarea')];
        const valid = inputs.reduce((ok, el) => el.reportValidity() && ok, true);
        if (!valid) {
            return;
        }
        if (this.form.notifySms && !this.form.customerPhone) {
            this.errorMessage = 'Enter a phone number, or untick "Notify by SMS".';
            return;
        }
        if (this.form.notifyEmail && !this.form.customerEmail) {
            this.errorMessage = 'Enter an email, or untick "Notify by email".';
            return;
        }

        this.isSaving = true;
        this.errorMessage = undefined;
        try {
            const req = {
                opportunityId: this._recordId,
                amount: Number(this.form.amount),
                customerName: this.form.customerName,
                customerEmail: this.form.customerEmail,
                customerPhone: this.form.customerPhone,
                description: this.form.description,
                expiryDays: parseInt(this.form.expiryDays, 10),
                notifySms: this.form.notifySms,
                notifyEmail: this.form.notifyEmail,
                acceptPartial: this.form.acceptPartial
            };
            this.createdLink = await createLink({ requestJson: JSON.stringify(req) });
            this.toast('Payment link sent', `${this.createdLink.Name} was created and sent to the customer.`, 'success');
            notifyRecordUpdateAvailable([{ recordId: this._recordId }]);
        } catch (e) {
            this.errorMessage = this.reduceError(e);
        } finally {
            this.isSaving = false;
        }
    }

    async handleCancelLink() {
        const ok = await LightningConfirm.open({
            message: `Cancel ${this.activeLink.Name}? The customer will no longer be able to pay with this link.`,
            label: 'Cancel payment link',
            theme: 'warning'
        });
        if (!ok) {
            return;
        }
        this.isSaving = true;
        this.errorMessage = undefined;
        try {
            const updated = await cancelLink({ paymentLinkId: this.activeLink.Id });
            this.toast('Link cancelled', `${updated.Name} is now ${updated.Status__c}.`, 'success');
            this.activeLink = undefined;
            notifyRecordUpdateAvailable([{ recordId: this._recordId }]);
        } catch (e) {
            this.errorMessage = this.reduceError(e);
        } finally {
            this.isSaving = false;
        }
    }

    handleCopyActive() {
        this.copy(this.activeLink.Short_URL__c);
    }
    handleCopyCreated() {
        this.copy(this.createdLink.Short_URL__c);
    }

    async copy(text) {
        try {
            await navigator.clipboard.writeText(text);
        } catch (e) {
            const ta = document.createElement('textarea');
            ta.value = text;
            this.template.querySelector('.copy-buffer').appendChild(ta);
            ta.select();
            document.execCommand('copy'); // eslint-disable-line
            ta.remove();
        }
        this.toast('Copied', text, 'success');
    }

    handleClose() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    reduceError(e) {
        if (!e) return 'Unknown error';
        if (e.body) {
            if (Array.isArray(e.body)) return e.body.map((b) => b.message).join(', ');
            if (e.body.message) return e.body.message;
        }
        return e.message || JSON.stringify(e);
    }
}
