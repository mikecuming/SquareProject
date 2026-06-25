import { LightningElement, api, track } from 'lwc';

import getProducts from '@salesforce/apex/SquarePayNowController.getProducts';
import createPaymentLink from '@salesforce/apex/SquarePayNowController.createPaymentLink';

export default class SquarePayNowWidget extends LightningElement {
  @api currency = 'AUD';
  @api connectionId; // ✅ comes from XML picklist (SquareConnections)

  @track products = [];
  @track selectedVariationId = '';
  @track quantity = 1;
  @track buyerName = '';
  @track buyerEmail = '';

  @track isBusy = false;
  @track errorMsg = '';
  @track infoMsg = '';

  _loadedForConnectionId;

  // ---------- computed ----------
  get hasConnection() {
    return !!this.connectionId;
  }

  get selectedProduct() {
    return this.products.find(p => p.variationId === this.selectedVariationId);
  }

  get payDisabled() {
    return (
      this.isBusy ||
      !this.connectionId ||
      !this.selectedVariationId ||
      !this.quantity ||
      this.quantity < 1
    );
  }

  get payLabel() {
    return this.isBusy ? 'Redirecting…' : 'Pay now with Square';
  }

  // Load when connectionId is set/changed by App Builder
  renderedCallback() {
    if (!this.connectionId) return;
    if (this._loadedForConnectionId === this.connectionId) return;

    this._loadedForConnectionId = this.connectionId;
    this.selectedVariationId = '';
    this.products = [];
    this.loadProducts();
  }

  // ---------- handlers ----------
  handleProductChange = (e) => {
    this.selectedVariationId = e.target.value;
  };

  handleQtyChange = (e) => {
    const n = Number(e.target.value);
    this.quantity = Number.isFinite(n) && n > 0 ? n : 1;
  };

  handleNameChange = (e) => {
    this.buyerName = e.target.value;
  };

  handleEmailChange = (e) => {
    this.buyerEmail = e.target.value;
  };

  // ---------- load products ----------
  async loadProducts() {
    this.errorMsg = '';
    this.infoMsg = 'Loading products…';
    this.isBusy = true;

    try {
      const rows = await getProducts({ connectionId: this.connectionId });
      this.products = (rows || []).map(p => ({
        ...p,
        displayPrice: this.formatMoney(p.priceCents, p.currencyCode)
      }));
      this.infoMsg = this.products.length ? '' : 'No products returned.';
    } catch (e) {
      this.errorMsg = this.normalizeError(e);
      this.infoMsg = '';
    } finally {
      this.isBusy = false;
    }
  }

  // ---------- pay ----------
  async handlePay() {
    this.errorMsg = '';
    this.infoMsg = 'Creating secure checkout…';
    this.isBusy = true;

    try {
      const returnOrigin = window.location.origin;   // VF redirect base
      const initiatedFromUrl = window.location.href; // store on session

      const resp = await createPaymentLink({
        connectionId: this.connectionId,
        variationId: this.selectedVariationId,
        quantity: this.quantity,
        buyerName: this.buyerName,
        buyerEmail: this.buyerEmail,
        returnOrigin,
        initiatedFromUrl
      });

      const target = resp?.longUrl || resp?.url;
      if (!target) throw new Error('Square did not return a checkout URL.');

      window.location.assign(target);
    } catch (e) {
      this.errorMsg = this.normalizeError(e);
      this.infoMsg = '';
      this.isBusy = false;
    }
  }

  // ---------- utils ----------
  formatMoney(cents, currencyCode) {
    const amount = (Number(cents || 0) / 100).toFixed(2);
    return `${amount} ${currencyCode || this.currency || ''}`.trim();
  }

  normalizeError(e) {
    return e?.body?.message || e?.message || JSON.stringify(e);
  }
}
