codeunit 90001 "PTE_T SalesPrepaymentTests"
{
    Access = Internal;
    Description = 'Description';
    InherentPermissions = X;
    Subtype = Test;

    trigger OnRun()
    begin
        IsInitialized := false;
    end;

    var
        Any: Codeunit Any;
        LibraryERM: Codeunit "Library - ERM";
        LibraryInventory: Codeunit "Library - Inventory";
        LibrarySales: Codeunit "Library - Sales";
        LibrarySetupStorage: Codeunit "Library - Setup Storage";
        LibraryTestInitialize: Codeunit "Library - Test Initialize";
        LibraryUtility: Codeunit "Library - Utility";
        LibraryVariableStorage: Codeunit "Library - Variable Storage";
        Assert: Codeunit "Library Assert";
        IsInitialized: Boolean;

    var
        CustomerGlobal: Record Customer;
        LineGLAccountGlobal: Record "G/L Account";
        ItemGlobal: Record Item;
        NegativeNoVATItemGlobal: Record Item;

    local procedure Initialize()
    begin
        LibraryTestInitialize.OnTestInitialize(Codeunit::"PTE_T SalesPrepaymentTests");
        ClearLastError();
        LibraryVariableStorage.Clear();
        LibrarySetupStorage.Restore();
        if IsInitialized then
            exit;

        LibraryTestInitialize.OnBeforeTestSuiteInitialize(Codeunit::"PTE_T SalesPrepaymentTests");

        Any.SetDefaultSeed();

        PrepareSetupForPrepayment();
        PrepareMasterdata();

        IsInitialized := true;
        Commit(); // Save masterdata changes for all tests

        LibrarySetupStorage.Save(Database::"Sales & Receivables Setup");

        LibraryTestInitialize.OnAfterTestSuiteInitialize(Codeunit::"PTE_T SalesPrepaymentTests");
    end;

    [Test]
    procedure OrderWithPricesExclVAT_LineDisc_ManualInvDisc_NegativePriceNoVATLine_PrepaymentInvoice_Test()
    var
        OrderSalesHeader: Record "Sales Header";
        SalesInvoiceHeader: Record "Sales Invoice Header";
        OrderSalesLine: Record "Sales Line";
    begin
        // [FEATURE] [Sales Prepayment]
        // [SCENARIO] Prices Excluding VAT, 100% prepayment, two item lines with line discounts (10%/20%),
        //            one non-inventory no-VAT negative-price line (unit price -1000, Allow Invoice Disc. = false),
        //            and a manually entered 10% invoice discount.
        //            Bug: UpdateDifferenceAmount in Codeunit 442 uses SalesHeader.Amount as cap which includes
        //            the negative no-VAT line, potentially causing incorrect buffer reduction.
        //            The negative line reduces the order total but not the per-line prepayment amounts;
        //            prepayment line amounts are redistributed before posting to prevent the invoice from exceeding the order.
        Initialize();

        // [GIVEN] Sales order: Prices Excluding VAT, 100% prepayment,
        //         Line 1 (price=1000, line disc=10%), Line 2 (price=1000, line disc=20%), Line 3 (price=-1000, no VAT)
        CreatePrepmtSalesOrderExclVATWithLineDiscAndNegNoVATLine(CustomerGlobal, OrderSalesHeader, OrderSalesLine);

        // [GIVEN] Invoice discount manually set to 10% (applies to Lines 1+2 only; Line 3 has Allow Inv. Disc. = false)
        SetInvDiscountManuallySimiliarToUI(10, OrderSalesHeader, OrderSalesLine);

        // [GIVEN] Prepayment line amounts are redistributed so their total equals the order total:
        //         Line 3 (price=-1000, 0% VAT, no prepayment) reduces the order amount but not the
        //         per-line prepmt amounts; redistribution absorbs the negative balance from Lines 1 and 2.
        UpdatePrepmtLineAmountsForNegativeLines(OrderSalesHeader);
        VerifyPrepmtLineAmountsSumToOrderTotal(OrderSalesHeader);

        // [WHEN] Prepayment invoice is posted
        SalesInvoiceHeader.Get(LibrarySales.PostSalesPrepaymentInvoice(OrderSalesHeader));

        // [THEN] Invoice amount matches the sum of Prepmt. Line Amounts on the order lines
        VerifyPrepaymentInvoiceMatchesLinePrepaymtAmounts(OrderSalesHeader, SalesInvoiceHeader);
    end;

    [Test]
    procedure OrderWithPricesInclVAT_LineDisc_ManualInvDisc_NegativePriceNoVATLine_PrepaymentInvoice_Test()
    var
        OrderSalesHeader: Record "Sales Header";
        SalesInvoiceHeader: Record "Sales Invoice Header";
        OrderSalesLine: Record "Sales Line";
    begin
        // [FEATURE] [Sales Prepayment]
        // [SCENARIO] Prices Including VAT, 100% prepayment, two item lines with line discounts (10%/20%),
        //            one non-inventory no-VAT negative-price line (unit price -1000, Allow Invoice Disc. = false),
        //            and a manually entered 10% invoice discount.
        //            Bug: UpdateDifferenceAmount in Codeunit 442 uses SalesHeader.Amount as cap which includes
        //            the negative no-VAT line, potentially causing incorrect buffer reduction.
        //            The negative line reduces the order total but not the per-line prepayment amounts;
        //            prepayment line amounts are redistributed before posting to prevent the invoice from exceeding the order.
        Initialize();

        // [GIVEN] Sales order: Prices Including VAT, 100% prepayment,
        //         Line 1 (price=1000, line disc=10%), Line 2 (price=1000, line disc=20%), Line 3 (price=-1000, no VAT)
        CreatePrepmtSalesOrderInclVATWithLineDiscAndNegNoVATLine(CustomerGlobal, OrderSalesHeader, OrderSalesLine);

        // [GIVEN] Invoice discount manually set to 10% (applies to Lines 1+2 only; Line 3 has Allow Inv. Disc. = false)
        SetInvDiscountManuallySimiliarToUI(10, OrderSalesHeader, OrderSalesLine);

        // [GIVEN] Prepayment line amounts are redistributed so their total equals the order total:
        //         Line 3 (price=-1000, 0% VAT, no prepayment) reduces the order amount but not the
        //         per-line prepmt amounts; redistribution absorbs the negative balance from Lines 1 and 2.
        UpdatePrepmtLineAmountsForNegativeLines(OrderSalesHeader);
        VerifyPrepmtLineAmountsSumToOrderTotal(OrderSalesHeader);

        // [WHEN] Prepayment invoice is posted
        SalesInvoiceHeader.Get(LibrarySales.PostSalesPrepaymentInvoice(OrderSalesHeader));

        // [THEN] Invoice amount matches the sum of Prepmt. Line Amounts on the order lines
        VerifyPrepaymentInvoiceMatchesLinePrepaymtAmounts(OrderSalesHeader, SalesInvoiceHeader);
    end;

    local procedure VerifyPrepaymentInvoiceMatchesLinePrepaymtAmounts(OrderSalesHeader: Record "Sales Header"; SalesInvoiceHeader: Record "Sales Invoice Header")
    var
        SalesLine: Record "Sales Line";
        ExpectedPrepmtAmt: Decimal;
        WrongAmountInclVATLbl: Label 'The invoice "Amount Including VAT" (%1) exceeds the order "Amount Including VAT" (%2).', Comment = '%1 = Amount Including VAT, %2 = Amount Including VAT', Locked = true;
    begin
        SalesLine.SetRange("Document Type", OrderSalesHeader."Document Type");
        SalesLine.SetRange("Document No.", OrderSalesHeader."No.");
        SalesLine.SetFilter(Type, '<>%1', SalesLine.Type::" ");
        if SalesLine.FindSet() then
            repeat
                ExpectedPrepmtAmt += SalesLine."Prepmt. Line Amount";
            until SalesLine.Next() = 0;

        OrderSalesHeader.CalcFields("Amount Including VAT");
        SalesInvoiceHeader.CalcFields(Amount, "Amount Including VAT");

        Assert.IsTrue(SalesInvoiceHeader."Amount Including VAT" <= OrderSalesHeader."Amount Including VAT", StrSubstNo(WrongAmountInclVATLbl, SalesInvoiceHeader."Amount Including VAT", OrderSalesHeader."Amount Including VAT"));
        if OrderSalesHeader."Prices Including VAT" then
            Assert.AreNearlyEqual(ExpectedPrepmtAmt, SalesInvoiceHeader."Amount Including VAT", 0.01, SalesInvoiceHeader.FieldCaption("Amount Including VAT"))
        else
            Assert.AreNearlyEqual(ExpectedPrepmtAmt, SalesInvoiceHeader.Amount, 0.01, SalesInvoiceHeader.FieldCaption(Amount));
    end;

    local procedure SetInvDiscountManuallySimiliarToUI(InvoiceDiscountPct: Decimal; var SalesHeader: Record "Sales Header"; var SalesLine: Record "Sales Line")
    var
        Currency: Record Currency;
        DocumentTotals: Codeunit "Document Totals";
        SalesCalcDiscountByType: Codeunit "Sales - Calc Discount By Type";
        AmountWithDiscountAllowed: Decimal;
        InvoiceDiscountAmount: Decimal;
    begin
        Currency.Initialize(SalesHeader."Currency Code");
        AmountWithDiscountAllowed := DocumentTotals.CalcTotalSalesAmountOnlyDiscountAllowed(SalesLine);
        InvoiceDiscountAmount := Round(AmountWithDiscountAllowed * InvoiceDiscountPct / 100, Currency."Amount Rounding Precision");
        SalesCalcDiscountByType.ApplyInvDiscBasedOnAmt(InvoiceDiscountAmount, SalesHeader);

        SalesHeader.GetBySystemId(SalesHeader.SystemId);
        SalesLine.GetBySystemId(SalesLine.SystemId);
        Assert.AreNotEqual(0, SalesHeader."Invoice Discount Value", SalesHeader.FieldCaption("Invoice Discount Value"));
        Assert.AreEqual(SalesHeader."Invoice Discount Calculation"::Amount, SalesHeader."Invoice Discount Calculation", SalesHeader.FieldCaption("Invoice Discount Calculation"));
    end;

    local procedure CreatePrepmtSalesOrderExclVATWithLineDiscAndNegNoVATLine(Customer: Record Customer; var SalesHeader: Record "Sales Header"; var SalesLine: Record "Sales Line")
    var
        NegDiscountSalesLine: Record "Sales Line";
        SecondSalesLine: Record "Sales Line";
    begin
        LibrarySales.CreateSalesHeader(SalesHeader, SalesHeader."Document Type"::Order, Customer."No.");
        SalesHeader.Validate("Prices Including VAT", false);
        SalesHeader.Validate("Prepayment %", 100);
        SalesHeader.Modify(true);

        // Line 1: unit price 1000 excl. VAT, 10% line discount → Line Amount = 900
        LibrarySales.CreateSalesLine(SalesLine, SalesHeader, SalesLine.Type::Item, ItemGlobal."No.", 1);
        SalesLine.Validate("Unit Price", 1000);
        SalesLine.Validate("Line Discount %", 10);
        SalesLine.Modify(true);

        // Line 2: unit price 1000 excl. VAT, 20% line discount → Line Amount = 800
        LibrarySales.CreateSalesLine(SecondSalesLine, SalesHeader, SecondSalesLine.Type::Item, ItemGlobal."No.", 1);
        SecondSalesLine.Validate("Unit Price", 1000);
        SecondSalesLine.Validate("Line Discount %", 20);
        SecondSalesLine.Modify(true);

        // Line 3: non-inventory, 0% VAT, negative unit price → Line Amount = -1000
        //         Prepayment % must be set to 0 first so BC accepts the negative unit price
        LibrarySales.CreateSalesLine(NegDiscountSalesLine, SalesHeader, NegDiscountSalesLine.Type::Item, NegativeNoVATItemGlobal."No.", 1);
        NegDiscountSalesLine.Validate("Prepayment %", 0);
        NegDiscountSalesLine.Validate("Unit Price", -1000);
        NegDiscountSalesLine.Modify(true);

        SalesLine.Get(SalesLine.RecordId());
    end;

    local procedure CreatePrepmtSalesOrderInclVATWithLineDiscAndNegNoVATLine(Customer: Record Customer; var SalesHeader: Record "Sales Header"; var SalesLine: Record "Sales Line")
    var
        NegDiscountSalesLine: Record "Sales Line";
        SecondSalesLine: Record "Sales Line";
    begin
        LibrarySales.CreateSalesHeader(SalesHeader, SalesHeader."Document Type"::Order, Customer."No.");
        SalesHeader.Validate("Prices Including VAT", true);
        SalesHeader.Validate("Prepayment %", 100);
        SalesHeader.Modify(true);

        // Line 1: unit price 1000 incl. VAT, 10% line discount → Line Amount = 900
        LibrarySales.CreateSalesLine(SalesLine, SalesHeader, SalesLine.Type::Item, ItemGlobal."No.", 1);
        SalesLine.Validate("Unit Price", 1000);
        SalesLine.Validate("Line Discount %", 10);
        SalesLine.Modify(true);

        // Line 2: unit price 1000 incl. VAT, 20% line discount → Line Amount = 800
        LibrarySales.CreateSalesLine(SecondSalesLine, SalesHeader, SecondSalesLine.Type::Item, ItemGlobal."No.", 1);
        SecondSalesLine.Validate("Unit Price", 1000);
        SecondSalesLine.Validate("Line Discount %", 20);
        SecondSalesLine.Modify(true);

        // Line 3: non-inventory, 0% VAT, negative unit price → Line Amount = -1000
        //         Prepayment % must be set to 0 first so BC accepts the negative unit price
        LibrarySales.CreateSalesLine(NegDiscountSalesLine, SalesHeader, NegDiscountSalesLine.Type::Item, NegativeNoVATItemGlobal."No.", 1);
        NegDiscountSalesLine.Validate("Prepayment %", 0);
        NegDiscountSalesLine.Validate("Unit Price", -1000);
        NegDiscountSalesLine.Modify(true);

        SalesLine.Get(SalesLine.RecordId());
    end;

    local procedure UpdatePrepmtLineAmountsForNegativeLines(SalesHeader: Record "Sales Header")
    var
        NegativeSalesLine: Record "Sales Line";
        SalesLine: Record "Sales Line";
        NewPrepaymentLineAmount: Decimal;
        RemainingAmount: Decimal;
    begin
        if SalesHeader."Prepayment %" = 0 then
            exit;

        // Reset all positive-amount lines to the header prepayment %
        SalesLine.SetRange("Document Type", SalesHeader."Document Type");
        SalesLine.SetRange("Document No.", SalesHeader."No.");
        SalesLine.SetFilter(Type, '<>%1', SalesLine.Type::" ");
        SalesLine.SetFilter("Line Amount", '>0');
        if SalesLine.FindSet(true) then
            repeat
                SalesLine.Validate("Prepayment %", SalesHeader."Prepayment %");
                SalesLine.Modify(true);
            until SalesLine.Next() = 0;

        // Redistribute: for each negative-price item line, absorb its amount from other lines' prepmt amounts
        NegativeSalesLine.SetRange("Document Type", SalesHeader."Document Type");
        NegativeSalesLine.SetRange("Document No.", SalesHeader."No.");
        NegativeSalesLine.SetRange(Type, NegativeSalesLine.Type::Item);
        NegativeSalesLine.SetFilter("Line Amount", '<0');
        if not NegativeSalesLine.FindSet() then
            exit;
        repeat
            RemainingAmount := NegativeSalesLine."Line Amount" - NegativeSalesLine."Inv. Discount Amount";
            while RemainingAmount <> 0 do begin
                // Try same VAT Prod. Posting Group first, then fall back to any
                SalesLine.Reset();
                SalesLine.SetRange("Document Type", SalesHeader."Document Type");
                SalesLine.SetRange("Document No.", SalesHeader."No.");
                SalesLine.SetFilter(Type, '<>%1', SalesLine.Type::" ");
                SalesLine.SetFilter("Line No.", '<>%1', NegativeSalesLine."Line No.");
                SalesLine.SetFilter("Prepmt. Line Amount", '<>0');
                SalesLine.SetRange("VAT Prod. Posting Group", NegativeSalesLine."VAT Prod. Posting Group");
                if not SalesLine.FindFirst() then begin
                    SalesLine.SetRange("VAT Prod. Posting Group");
                    SalesLine.FindFirst();
                end;

                if Abs(RemainingAmount) > SalesLine."Prepmt. Line Amount" then begin
                    RemainingAmount := RemainingAmount + SalesLine."Prepmt. Line Amount";
                    SalesLine.Validate("Prepmt. Line Amount", 0);
                end else begin
                    NewPrepaymentLineAmount := SalesLine."Prepmt. Line Amount" + RemainingAmount;
                    RemainingAmount := 0;
                    SalesLine.Validate("Prepmt. Line Amount", NewPrepaymentLineAmount);
                end;
                SalesLine.Modify(true);
            end;
        until NegativeSalesLine.Next() = 0;
    end;

    local procedure VerifyPrepmtLineAmountsSumToOrderTotal(var SalesHeader: Record "Sales Header")
    var
        SalesLine: Record "Sales Line";
        TotalPrepmtLineAmount: Decimal;
    begin
        SalesLine.SetRange("Document Type", SalesHeader."Document Type");
        SalesLine.SetRange("Document No.", SalesHeader."No.");
        SalesLine.SetFilter(Type, '<>%1', SalesLine.Type::" ");
        SalesLine.CalcSums("Prepmt. Line Amount");
        TotalPrepmtLineAmount := SalesLine."Prepmt. Line Amount";

        SalesHeader.CalcFields(Amount, "Amount Including VAT");
        if SalesHeader."Prices Including VAT" then
            Assert.AreNearlyEqual(SalesHeader."Amount Including VAT", TotalPrepmtLineAmount, 0.01, SalesLine.FieldCaption("Prepmt. Line Amount"))
        else
            Assert.AreNearlyEqual(SalesHeader.Amount, TotalPrepmtLineAmount, 0.01, SalesLine.FieldCaption("Prepmt. Line Amount"));
    end;

    local procedure PrepareSetupForPrepayment()
    var
        SalesReceivablesSetup: Record "Sales & Receivables Setup";
    begin
        LibraryUtility.UpdateSetupNoSeriesCode(Database::"Sales & Receivables Setup", SalesReceivablesSetup.FieldNo("Posted Prepmt. Cr. Memo Nos."));
        LibraryUtility.UpdateSetupNoSeriesCode(Database::"Sales & Receivables Setup", SalesReceivablesSetup.FieldNo("Posted Prepmt. Inv. Nos."));

        SalesReceivablesSetup.Get();
        SalesReceivablesSetup.Validate("Check Prepmt. when Posting", true);
        SalesReceivablesSetup.Modify(true);
    end;

    local procedure PrepareMasterdata()
    begin
        LibrarySales.CreatePrepaymentVATSetup(LineGLAccountGlobal, "Tax Calculation Type"::"Normal VAT");

        CustomerGlobal.Get(CreateCustomerWithPostingSetup(LineGLAccountGlobal));
        ItemGlobal.Get(CreateItemWithPostingSetup(LineGLAccountGlobal));
        NegativeNoVATItemGlobal.Get(CreateNegativeNoVATNonInventoryItem());
    end;

    local procedure CreateCustomerWithPostingSetup(LineGLAccount: Record "G/L Account"): Code[20]
    var
        Customer: Record Customer;
    begin
        LibrarySales.CreateCustomer(Customer);
        Customer.Validate("Gen. Bus. Posting Group", LineGLAccount."Gen. Bus. Posting Group");
        Customer.Validate("VAT Bus. Posting Group", LineGLAccount."VAT Bus. Posting Group");
        Customer.Modify(true);
        exit(Customer."No.");
    end;

    local procedure CreateItemWithPostingSetup(LineGLAccount: Record "G/L Account"): Code[20]
    var
        Item: Record Item;
    begin
        LibraryInventory.CreateItem(Item);
        Item.Validate("Unit Price", 10 * Any.DecimalInRange(99, 3));
        Item.Validate("Gen. Prod. Posting Group", LineGLAccount."Gen. Prod. Posting Group");
        Item.Validate("VAT Prod. Posting Group", LineGLAccount."VAT Prod. Posting Group");
        Item.Modify(true);
        exit(Item."No.");
    end;

    local procedure CreateNegativeNoVATNonInventoryItem(): Code[20]
    var
        PurchaseVATAccount: Record "G/L Account";
        SalesVATAccount: Record "G/L Account";
        Item: Record Item;
        VATPostingSetup: Record "VAT Posting Setup";
        VATProductPostingGroup: Record "VAT Product Posting Group";
    begin
        LibraryInventory.CreateNonInventoryTypeItem(Item);
        Item.Validate("Unit Price", 10);
        Item.Validate("Gen. Prod. Posting Group", LineGLAccountGlobal."Gen. Prod. Posting Group");
        LibraryERM.CreateVATProductPostingGroup(VATProductPostingGroup);
        LibraryERM.CreateVATPostingSetup(VATPostingSetup, LineGLAccountGlobal."VAT Bus. Posting Group", VATProductPostingGroup.Code);
        VATPostingSetup."VAT Calculation Type" := "Tax Calculation Type"::"Normal VAT";
        VATPostingSetup."VAT %" := 0;
        LibraryERM.CreateGLAccount(SalesVATAccount);
        LibraryERM.CreateGLAccount(PurchaseVATAccount);
        VATPostingSetup."Sales VAT Account" := SalesVATAccount."No.";
        VATPostingSetup."Purchase VAT Account" := PurchaseVATAccount."No.";
        VATPostingSetup.Modify(true);
        Item.Validate("VAT Prod. Posting Group", VATProductPostingGroup.Code);
        Item.Validate("Allow Invoice Disc.", false);
        Item.Modify(true);
        exit(Item."No.");
    end;
}