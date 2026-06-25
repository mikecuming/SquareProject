import { LightningElement, track } from 'lwc';
import getSetupStatus from '@salesforce/apex/SquareAdminController.getSetupStatus';
import getConnections from '@salesforce/apex/SquareAdminController.getConnections';
import startOAuth from '@salesforce/apex/SquareAdminController.startOAuth';
import removeConnection from '@salesforce/apex/SquareAdminController.removeConnection';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';

export default class SquareConnectionsManager extends LightningElement {
  @track setup;
  @track connections = [];
  @track isBusy = false;

  connectedCallback() {
    this.refreshAll();
  }

  // ---- safe setup getters ----
  get setupLoaded() {
    return !!this.setup;
  }

  get hasWarnings() {
    return (this.setup?.warnings?.length || 0) > 0;
  }

  get warnings() {
    return this.setup?.warnings || [];
  }

  get envLabel() {
    return this.setup?.environment || 'Unknown';
  }

  get envPillClass() {
    const env = (this.setup?.environment || '').toUpperCase();
    if (env.includes('SANDBOX')) return 'pill sandbox';
    if (env.includes('PROD')) return 'pill prod';
    return 'pill';
  }

  get hasSquareConfig() {
    return !!this.setup?.hasSquareConfig;
  }

  get squareConfigText() {
    return this.hasSquareConfig ? 'OK' : 'Missing';
  }

  get squareConfigClass() {
    return this.hasSquareConfig ? 'val ok' : 'val bad';
  }

 
  get connectButtonLabel() {
    return this.isBusy ? 'Working…' : 'Connect Square';
  }

  get hasClientId() {
    return !!this.setup?.hasClientId;
  }

  get hasClientSecret() {
    return !!this.setup?.hasClientSecret;
  }

  get hasRedirectUrl() {
    return !!this.setup?.hasRedirectUrl;
  }

  get clientIdText() {
    return this.hasClientId ? 'OK' : 'Missing';
  }
  get clientIdClass() {
    return this.hasClientId ? 'val ok' : 'val bad';
  }

  get clientSecretText() {
    return this.hasClientSecret ? 'OK' : 'Missing';
  }
  get clientSecretClass() {
    return this.hasClientSecret ? 'val ok' : 'val bad';
  }

  get redirectUrlText() {
    return this.hasRedirectUrl ? 'OK' : 'Missing';
  }
  get redirectUrlClass() {
    return this.hasRedirectUrl ? 'val ok' : 'val bad';
  }

  get expectedRedirectUrl() {
    return this.setup?.expectedRedirectUrl || '';
  }

  get redirectUrlValue() {
    return this.setup?.redirectUrlValue || '';
  }

  get squareConfigRecordUrl() {
  return this.setup?.squareConfigSetupUrl || this.customMetadataUrl;
}


  get disableAdd() {
    return (
      this.isBusy ||
      !this.setupLoaded ||
      !this.hasClientId ||
      !this.hasClientSecret ||
      !this.hasRedirectUrl
    );
  }

  // ---- connections derived ----
  get hasConnections() {
    return (this.connections?.length || 0) > 0;
  }

  get connectionsCount() {
    return this.connections?.length || 0;
  }

  // ---- links ----
  get customMetadataUrl() {
    return '/lightning/setup/CustomMetadata/home';
  }

  // ---- actions ----
  async refreshAll() {
    this.isBusy = true;
    try {
      this.setup = await getSetupStatus();

      const rawConnections = await getConnections();
      this.connections = (rawConnections || []).map((c) => {
        const statusClass = this.computeStatusClass(c.status);
        const expiresDisplay = this.formatDate(c.expiresAt);
        const merchantDisplay = c.merchantName || c.merchantId || '—';
        return {
          ...c,
          statusClass,
          expiresDisplay,
          merchantDisplay
        };
      });
    } catch (e) {
      this.toast('Error', this.errMsg(e), 'error');
    } finally {
      this.isBusy = false;
    }
  }

  async handleAdd() {
    this.isBusy = true;
    try {
      // pass relative url so callback can safely redirect back
      const returnUrl = window.location.pathname + window.location.search + window.location.hash;
      const url = await startOAuth({ returnUrl });
      window.location.assign(url);
    } catch (e) {
      this.toast('Error', this.errMsg(e), 'error');
    } finally {
      this.isBusy = false;
    }
  }

  async handleRemove(event) {
    const id = event.currentTarget.dataset.id;
    // eslint-disable-next-line no-alert
    const ok = confirm('Remove this Square connection? This will revoke it in Square and remove it from Salesforce.');
    if (!ok) return;

    this.isBusy = true;
    try {
      await removeConnection({ connectionId: id });
      this.toast('Success', 'Connection removed.', 'success');
      await this.refreshAll();
    } catch (e) {
      this.toast('Error', this.errMsg(e), 'error');
    } finally {
      this.isBusy = false;
    }
  }

  async copyExpectedRedirectUrl() {
    try {
      const text = this.expectedRedirectUrl;
      if (!text) {
        this.toast('Nothing to copy', 'Expected Redirect URL is not available yet.', 'warning');
        return;
      }
      await navigator.clipboard.writeText(text);
      this.toast('Copied', 'Expected Redirect URL copied to clipboard.', 'success');
    } catch (e) {
      this.toast('Copy failed', 'Please copy the Expected Redirect URL manually.', 'warning');
    }
  }

  async copyRedirectUrl() {
    try {
      const text = this.redirectUrlValue;
      if (!text) {
        this.toast('Nothing to copy', 'Redirect URL is not set in metadata.', 'warning');
        return;
      }
      await navigator.clipboard.writeText(text);
      this.toast('Copied', 'Redirect URL copied to clipboard.', 'success');
    } catch (e) {
      this.toast('Copy failed', 'Please copy the Redirect URL manually.', 'warning');
    }
  }

  // ---- helpers ----
  computeStatusClass(status) {
    const s = (status || '').toLowerCase();
    if (s === 'active') return 'pill active';
    if (s === 'inactive') return 'pill inactive';
    if (s === 'revoked') return 'pill revoked';
    return 'pill';
  }

  formatDate(dt) {
    if (!dt) return '—';
    try {
      return new Intl.DateTimeFormat(undefined, {
        year: 'numeric',
        month: 'short',
        day: '2-digit',
        hour: '2-digit',
        minute: '2-digit'
      }).format(new Date(dt));
    } catch {
      return String(dt);
    }
  }

  toast(title, message, variant) {
    this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
  }

  errMsg(e) {
    return e?.body?.message || e?.message || 'Unexpected error';
  }
}
