import { describe, it, expect, beforeEach } from 'vitest';
import { Clarinet, Tx, Chain, Account, types } from '@hirosystems/clarinet-sdk';

const CONTRACT_NAME = 'prefect-payment';

describe('Prefect Payment Platform Tests', () => {
  let chain;
  let accounts;
  let deployer;
  let user1;
  let user2;

  beforeEach(() => {
    const clarinet = new Clarinet();
    chain = clarinet.createEmptyChain();
    accounts = clarinet.getAccounts();
    deployer = accounts.get('deployer');
    user1 = accounts.get('wallet_1');
    user2 = accounts.get('wallet_2');
  });

  describe('Contract Deployment', () => {
    it('should deploy successfully', () => {
      const deployTx = Tx.contractCall(
        CONTRACT_NAME,
        'get-platform-stats',
        [],
        deployer.address
      );

      const block = chain.mineBlock([deployTx]);
      const receipt = block.receipts[0];
      
      expect(receipt.result).toContain('total-payments');
      expect(receipt.result).toContain('total-volume');
      expect(receipt.result).toContain('fee-rate');
    });
  });

  describe('Deposit and Withdrawal', () => {
    it('should allow users to deposit STX', () => {
      const depositAmount = 1000000; // 1 STX in microSTX

      const depositTx = Tx.contractCall(
        CONTRACT_NAME,
        'deposit',
        [types.uint(depositAmount)],
        user1.address
      );

      const block = chain.mineBlock([depositTx]);
      const receipt = block.receipts[0];

      expect(receipt.result).toBe('(ok true)');

      // Check balance
      const balanceCheck = Tx.contractCall(
        CONTRACT_NAME,
        'get-user-balance',
        [types.principal(user1.address)],
        user1.address
      );

      const balanceBlock = chain.mineBlock([balanceCheck]);
      const balanceReceipt = balanceBlock.receipts[0];

      expect(balanceReceipt.result).toContain(`balance: u${depositAmount}`);
    });

    it('should allow users to withdraw STX', () => {
      const depositAmount = 2000000; // 2 STX
      const withdrawAmount = 500000;  // 0.5 STX

      // First deposit
      const depositTx = Tx.contractCall(
        CONTRACT_NAME,
        'deposit',
        [types.uint(depositAmount)],
        user1.address
      );

      // Then withdraw
      const withdrawTx = Tx.contractCall(
        CONTRACT_NAME,
        'withdraw',
        [types.uint(withdrawAmount)],
        user1.address
      );

      const block = chain.mineBlock([depositTx, withdrawTx]);
      
      expect(block.receipts[0].result).toBe('(ok true)');
      expect(block.receipts[1].result).toBe('(ok true)');
    });

    it('should reject withdrawal when insufficient funds', () => {
      const withdrawTx = Tx.contractCall(
        CONTRACT_NAME,
        'withdraw',
        [types.uint(1000000)],
        user1.address
      );

      const block = chain.mineBlock([withdrawTx]);
      const receipt = block.receipts[0];

      expect(receipt.result).toBe('(err u101)'); // ERR_INSUFFICIENT_FUNDS
    });
  });

  describe('Payment Processing', () => {
    beforeEach(() => {
      // Setup: Both users deposit funds
      const setupTxs = [
        Tx.contractCall(
          CONTRACT_NAME,
          'deposit',
          [types.uint(5000000)], // 5 STX
          user1.address
        ),
        Tx.contractCall(
          CONTRACT_NAME,
          'deposit',
          [types.uint(3000000)], // 3 STX
          user2.address
        )
      ];

      chain.mineBlock(setupTxs);
    });

    it('should create a payment successfully', () => {
      const paymentAmount = 1000000; // 1 STX
      const metadata = 'Test payment';

      const createPaymentTx = Tx.contractCall(
        CONTRACT_NAME,
        'create-payment',
        [
          types.principal(user2.address),
          types.uint(paymentAmount),
          types.utf8(metadata)
        ],
        user1.address
      );

      const block = chain.mineBlock([createPaymentTx]);
      const receipt = block.receipts[0];

      expect(receipt.result).toBe('(ok u1)'); // First payment ID

      // Verify payment exists
      const getPaymentTx = Tx.contractCall(
        CONTRACT_NAME,
        'get-payment',
        [types.uint(1)],
        user1.address
      );

      const paymentBlock = chain.mineBlock([getPaymentTx]);
      const paymentReceipt = paymentBlock.receipts[0];

      expect(paymentReceipt.result).toContain('amount: u1000000');
      expect(paymentReceipt.result).toContain('status: "pending"');
    });

    it('should calculate fees correctly', () => {
      const paymentAmount = 1000000; // 1 STX
      
      const feeCheckTx = Tx.contractCall(
        CONTRACT_NAME,
        'calculate-fee',
        [types.uint(paymentAmount)],
        user1.address
      );

      const block = chain.mineBlock([feeCheckTx]);
      const receipt = block.receipts[0];

      // Default fee rate is 250 basis points (2.5%)
      // Expected fee: 1000000 * 250 / 10000 = 25000
      expect(receipt.result).toBe('u25000');
    });

    it('should process payment successfully', () => {
      // Create payment first
      const createPaymentTx = Tx.contractCall(
        CONTRACT_NAME,
        'create-payment',
        [
          types.principal(user2.address),
          types.uint(1000000),
          types.utf8('Test payment')
        ],
        user1.address
      );

      // Process the payment
      const processPaymentTx = Tx.contractCall(
        CONTRACT_NAME,
        'process-payment',
        [types.uint(1)],
        user1.address
      );

      const block = chain.mineBlock([createPaymentTx, processPaymentTx]);

      expect(block.receipts[0].result).toBe('(ok u1)');
      expect(block.receipts[1].result).toBe('(ok true)');

      // Verify payment status changed
      const getPaymentTx = Tx.contractCall(
        CONTRACT_NAME,
        'get-payment',
        [types.uint(1)],
        user1.address
      );

      const paymentBlock = chain.mineBlock([getPaymentTx]);
      const paymentReceipt = paymentBlock.receipts[0];

      expect(paymentReceipt.result).toContain('status: "completed"');
    });

    it('should reject payment with insufficient funds', () => {
      const paymentAmount = 10000000; // 10 STX (more than user1 has)

      const createPaymentTx = Tx.contractCall(
        CONTRACT_NAME,
        'create-payment',
        [
          types.principal(user2.address),
          types.uint(paymentAmount),
          types.utf8('Large payment')
        ],
        user1.address
      );

      const block = chain.mineBlock([createPaymentTx]);
      const receipt = block.receipts[0];

      expect(receipt.result).toBe('(err u101)'); // ERR_INSUFFICIENT_FUNDS
    });
  });

  describe('Escrow Functionality', () => {
    beforeEach(() => {
      // Setup: User1 deposits funds
      const depositTx = Tx.contractCall(
        CONTRACT_NAME,
        'deposit',
        [types.uint(3000000)], // 3 STX
        user1.address
      );

      chain.mineBlock([depositTx]);
    });

    it('should create escrow successfully', () => {
      const escrowAmount = 1000000; // 1 STX
      const unlockDelay = 10;

      const createEscrowTx = Tx.contractCall(
        CONTRACT_NAME,
        'create-escrow',
        [
          types.uint(escrowAmount),
          types.uint(unlockDelay)
        ],
        user1.address
      );

      const block = chain.mineBlock([createEscrowTx]);
      const receipt = block.receipts[0];

      expect(receipt.result).toBe('(ok u1)'); // First escrow ID

      // Check that funds are escrowed
      const balanceCheck = Tx.contractCall(
        CONTRACT_NAME,
        'get-user-balance',
        [types.principal(user1.address)],
        user1.address
      );

      const balanceBlock = chain.mineBlock([balanceCheck]);
      const balanceReceipt = balanceBlock.receipts[0];

      expect(balanceReceipt.result).toContain('escrowed: u1000000');
    });
  });

  describe('Admin Functions', () => {
    it('should allow owner to set platform fee rate', () => {
      const newFeeRate = 500; // 5%

      const setFeeTx = Tx.contractCall(
        CONTRACT_NAME,
        'set-platform-fee-rate',
        [types.uint(newFeeRate)],
        deployer.address
      );

      const block = chain.mineBlock([setFeeTx]);
      const receipt = block.receipts[0];

      expect(receipt.result).toBe('(ok true)');

      // Verify fee rate changed
      const statsCheck = Tx.contractCall(
        CONTRACT_NAME,
        'get-platform-stats',
        [],
        deployer.address
      );

      const statsBlock = chain.mineBlock([statsCheck]);
      const statsReceipt = statsBlock.receipts[0];

      expect(statsReceipt.result).toContain('fee-rate: u500');
    });

    it('should reject non-owner fee rate changes', () => {
      const setFeeTx = Tx.contractCall(
        CONTRACT_NAME,
        'set-platform-fee-rate',
        [types.uint(500)],
        user1.address
      );

      const block = chain.mineBlock([setFeeTx]);
      const receipt = block.receipts[0];

      expect(receipt.result).toBe('(err u100)'); // ERR_UNAUTHORIZED
    });

    it('should allow owner to toggle emergency pause', () => {
      const pauseTx = Tx.contractCall(
        CONTRACT_NAME,
        'toggle-emergency-pause',
        [],
        deployer.address
      );

      const block = chain.mineBlock([pauseTx]);
      const receipt = block.receipts[0];

      expect(receipt.result).toBe('(ok true)'); // Returns paused state

      // Verify platform is paused
      const statsCheck = Tx.contractCall(
        CONTRACT_NAME,
        'get-platform-stats',
        [],
        deployer.address
      );

      const statsBlock = chain.mineBlock([statsCheck]);
      const statsReceipt = statsBlock.receipts[0];

      expect(statsReceipt.result).toContain('is-paused: true');
    });
  });

  describe('User Statistics', () => {
    it('should track user statistics correctly', () => {
      // Setup deposits
      const depositTx = Tx.contractCall(
        CONTRACT_NAME,
        'deposit',
        [types.uint(5000000)],
        user1.address
      );

      // Create a payment to generate stats
      const paymentTx = Tx.contractCall(
        CONTRACT_NAME,
        'create-payment',
        [
          types.principal(user2.address),
          types.uint(1000000),
          types.utf8('Stats test')
        ],
        user1.address
      );

      const block = chain.mineBlock([depositTx, paymentTx]);

      // Check user1 stats (sender)
      const statsCheck = Tx.contractCall(
        CONTRACT_NAME,
        'get-user-stats',
        [types.principal(user1.address)],
        user1.address
      );

      const statsBlock = chain.mineBlock([statsCheck]);
      const statsReceipt = statsBlock.receipts[0];

      expect(statsReceipt.result).toContain('total-sent: u1000000');
      expect(statsReceipt.result).toContain('payment-count: u1');
    });
  });
});