import { LightningElement, api, track } from 'lwc';
import createDonationLink from '@salesforce/apex/SquareCheckoutController.createDonationLink';

export default class SquareDonationCheckout extends LightningElement {
  @api currency = 'AUD';

  // If you want to override where the VF callback is hosted, you can still pass this in.
  // But best practice: pass origin only. We'll default to window.location.origin.
  @api returnUrl;

  @track amount = 10; // dollars
  @track name = '';
  @track email = '';

  @track isBusy = false;
  @track errorMsg = '';
  @track infoMsg = '';

  get donateDisabled() {
    const dollars = Number(this.amount);
    return this.isBusy;
  }

  get donateLabel() {
    return this.isBusy ? 'Redirecting…' : 'Donate with Square';
  }

  onAmountInput = (e) => (this.amount = e.target.value);
  onNameInput = (e) => (this.name = e.target.value);
  onEmailInput = (e) => (this.email = e.target.value);

  async handleDonate() {
    this.errorMsg = '';
    this.infoMsg = '';

    const dollars = Number(this.amount);
    // if (!dollars || dollars <= 0) {
    //   this.errorMsg = 'Please enter a valid amount.';
    //   return;
    // }

    this.isBusy = true;
    this.infoMsg = 'Creating secure checkout…';

    try {
      const amountCents = Math.round(dollars * 100);

      // ✅ origin only for VF callback base
      const origin = (this.returnUrl && this.returnUrl.trim()) ? this.returnUrl.trim() : window.location.origin;

      // ✅ exact URL user started on (store in session)
      const initiatedFromUrl = window.location.href;

      const resp = await createDonationLink({
        amountCents,
        currencyCode: this.currency,
        donorName: this.name,
        donorEmail: this.email,
        returnUrl: origin,
        initiatedFromUrl
      });

      const target = resp?.longUrl || resp?.url;
      if (!target) throw new Error('Square did not return a checkout URL.');

      window.location.assign(target);
    } catch (e) {
      this.errorMsg = e?.body?.message || e?.message || 'Unexpected error';
      this.infoMsg = '';
      this.isBusy = false;
    }
  }
}
