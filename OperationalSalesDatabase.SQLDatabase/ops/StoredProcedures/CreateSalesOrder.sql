CREATE   PROCEDURE ops.CreateSalesOrder
    @ClientOrderReference UNIQUEIDENTIFIER,
    @CustomerID INT,
    @ProductID INT,
    @OrderQuantity SMALLINT,
    @DueDate DATETIME2,
    @UnitPriceDiscount DECIMAL(9,4) = 0
AS
BEGIN
    SET NOCOUNT ON;

    -- 1. SZYBKA ŚCIEŻKA: Sprawdzenie idempotencji
    DECLARE @ExistingSalesOrderID INT;
    SELECT @ExistingSalesOrderID = SalesOrderID
    FROM ops.SalesOrder
    WHERE ClientOrderReference = @ClientOrderReference;

    IF @ExistingSalesOrderID IS NOT NULL
    BEGIN
        SELECT
            so.SalesOrderID,
            so.ClientOrderReference,
            so.CustomerID,
            sol.ProductID,
            sol.OrderQuantity,
            sol.UnitPrice,
            sol.UnitPriceDiscount,
            so.SubTotal,
            'SUCCESS_IDEMPOTENT' AS Result
        FROM ops.SalesOrder so
        JOIN ops.SalesOrderLine sol ON so.SalesOrderID = sol.SalesOrderID
        WHERE so.SalesOrderID = @ExistingSalesOrderID;
        RETURN;
    END

    -- 2. ZAPIS TRANSAKCYJNY
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @CurrentPrice DECIMAL(19,4);
        SELECT @CurrentPrice = ListPrice FROM SalesLT.Product WHERE ProductID = @ProductID;

        INSERT INTO ops.SalesOrder (ClientOrderReference, CustomerID, OrderDate, DueDate, OrderStatus, SubTotal)
        VALUES (@ClientOrderReference, @CustomerID, SYSUTCDATETIME(), @DueDate, 'Pending', 0);
        
        DECLARE @NewSalesOrderID INT;
        SELECT @NewSalesOrderID = SalesOrderID
        FROM ops.SalesOrder
        WHERE ClientOrderReference = @ClientOrderReference;

        DECLARE @LineTotal DECIMAL(19,4) = CONVERT(decimal(19,4), @OrderQuantity * @CurrentPrice * (1 - @UnitPriceDiscount));

        INSERT INTO ops.SalesOrderLine (SalesOrderID, ProductID, OrderQuantity, UnitPrice, UnitPriceDiscount)
        VALUES (@NewSalesOrderID, @ProductID, @OrderQuantity, @CurrentPrice, @UnitPriceDiscount);

        UPDATE ops.SalesOrder SET SubTotal = @LineTotal WHERE SalesOrderID = @NewSalesOrderID;

        COMMIT TRANSACTION;

        SELECT
            @NewSalesOrderID AS SalesOrderID,
            @ClientOrderReference AS ClientOrderReference,
            @CustomerID AS CustomerID,
            @ProductID AS ProductID,
            @OrderQuantity AS OrderQuantity,
            @CurrentPrice AS UnitPrice,
            @UnitPriceDiscount AS UnitPriceDiscount,
            @LineTotal AS SubTotal,
            'SUCCESS_CREATED' AS Result;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 
            ROLLBACK TRANSACTION;
        
        IF ERROR_NUMBER() = 2627 OR ERROR_NUMBER() = 2601
        BEGIN
            SELECT @ExistingSalesOrderID = SalesOrderID
            FROM ops.SalesOrder
            WHERE ClientOrderReference = @ClientOrderReference;
            
            IF @ExistingSalesOrderID IS NOT NULL
            BEGIN
                SELECT
                    so.SalesOrderID,
                    so.ClientOrderReference,
                    so.CustomerID,
                    sol.ProductID,
                    sol.OrderQuantity,
                    sol.UnitPrice,
                    sol.UnitPriceDiscount,
                    so.SubTotal,
                    'SUCCESS_IDEMPOTENT_RACE_CONDITION' AS Result
                FROM ops.SalesOrder so
                JOIN ops.SalesOrderLine sol ON so.SalesOrderID = sol.SalesOrderID
                WHERE so.SalesOrderID = @ExistingSalesOrderID;
                RETURN;
            END
        END
        
        DECLARE @ErrorMessage NVARCHAR(4000) = ERROR_MESSAGE();
        DECLARE @ErrorSeverity INT = ERROR_SEVERITY();
        DECLARE @ErrorState INT = ERROR_STATE();
        RAISERROR(@ErrorMessage, @ErrorSeverity, @ErrorState);
    END CATCH
END;

GO

