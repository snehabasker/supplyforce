@IsTest
private class SupplyGraphClientTest {
    @IsTest
    static void parsesSanctionedCompanyAndPicksTheLargestDriver() {
        SupplyGraphMock.install();
        Test.startTest();
        CompanyRisk r = new SupplyGraphClient().getCompanyRisk(SupplyGraphMock.SANCTIONED_LEI);
        Test.stopTest();

        Assert.areEqual(SupplyGraphMock.SANCTIONED_LEI, r.lei);
        Assert.areEqual(1.000, r.score);
        Assert.isTrue(r.sanctioned, 'a confirmed sanctions match must set sanctioned');
        // The API listed the small driver first; the top driver is the largest by value.
        Assert.areEqual('SANCTIONED', r.topSignal);
        Assert.isTrue(r.topDetail.startsWith('SANCTIONED (1.000): LEI_IDENTIFIER match'), r.topDetail);
        Assert.areEqual(2, r.explanations.size());
        Assert.areEqual('RU', r.country);
    }

    @IsTest
    static void inheritedRiskExplainsThePathAndIsNotASanction() {
        SupplyGraphMock.install();
        Test.startTest();
        CompanyRisk r = new SupplyGraphClient().getCompanyRisk(SupplyGraphMock.INHERITED_LEI);
        Test.stopTest();

        Assert.areEqual(0.083, r.score, 'rounded to the field scale of 3');
        Assert.areEqual(0.000, r.ownRisk);
        Assert.isFalse(r.sanctioned, 'a review-queue candidate is not a confirmed sanction');
        Assert.isTrue(r.topDetail.endsWith('via ASML HONG KONG LIMITED → ASML Holding N.V.'), r.topDetail);
        Assert.areEqual('NL', r.country, 'falls back to the legal country when HQ is null');
    }

    @IsTest
    static void zeroRiskCompanyHasNoDrivers() {
        SupplyGraphMock.install();
        Test.startTest();
        CompanyRisk r = new SupplyGraphClient().getCompanyRisk(SupplyGraphMock.CLEAN_LEI);
        Test.stopTest();

        Assert.isTrue(r.score == 0, String.valueOf(r.score));
        Assert.isNull(r.topSignal);
        Assert.isTrue(r.explanations.isEmpty());
    }

    @IsTest
    static void unknownCompanyIsANotFoundWithTheApiReason() {
        SupplyGraphMock.install();
        Test.startTest();
        try {
            new SupplyGraphClient().getCompanyRisk(SupplyGraphMock.UNKNOWN_LEI);
            Assert.fail('expected a SupplyGraphException');
        } catch (SupplyGraphClient.SupplyGraphException e) {
            Assert.isTrue(e.isNotFound());
            Assert.isTrue(e.getMessage().contains('no company with LEI'), e.getMessage());
        }
        Test.stopTest();
    }

    @IsTest
    static void invalidLeiFailsWithoutACallout() {
        SupplyGraphMock mock = SupplyGraphMock.install();
        for (String bad : new List<String>{ null, '', 'ASML', '724500y6duvhqd6oxn27', '724500Y6DUVHQD6OXN2X' }) {
            try {
                new SupplyGraphClient().getCompanyRisk(bad);
                Assert.fail('expected a failure for ' + bad);
            } catch (SupplyGraphClient.SupplyGraphException e) {
                Assert.isNull(e.statusCode);
                Assert.isFalse(e.isNotFound());
            }
        }
        Assert.isTrue(mock.requested.isEmpty(), 'no callout for an invalid LEI');
    }

    @IsTest
    static void serverErrorWithAnHtmlBodyReportsTheStatus() {
        SupplyGraphMock mock = SupplyGraphMock.install();
        mock.forcedStatus = 502;
        mock.forcedBody = '<html><body>Bad gateway from the tunnel</body></html>';
        try {
            new SupplyGraphClient().getCompanyRisk(SupplyGraphMock.CLEAN_LEI);
            Assert.fail('expected a SupplyGraphException');
        } catch (SupplyGraphClient.SupplyGraphException e) {
            Assert.areEqual(502, e.statusCode);
            Assert.isTrue(e.getMessage().contains('Bad gateway'), e.getMessage());
        }
    }

    @IsTest
    static void malformedJsonIsAFailureNotACrash() {
        SupplyGraphMock mock = SupplyGraphMock.install();
        mock.forcedStatus = 200;
        mock.forcedBody = '{"ref": "lei:';
        try {
            new SupplyGraphClient().getCompanyRisk(SupplyGraphMock.CLEAN_LEI);
            Assert.fail('expected a SupplyGraphException');
        } catch (SupplyGraphClient.SupplyGraphException e) {
            Assert.isTrue(e.getMessage().contains('malformed JSON'), e.getMessage());
        }
    }

    @IsTest
    static void nonObjectBodyIsAFailure() {
        SupplyGraphMock mock = SupplyGraphMock.install();
        mock.forcedStatus = 200;
        mock.forcedBody = '[1, 2]';
        try {
            new SupplyGraphClient().getCompanyRisk(SupplyGraphMock.CLEAN_LEI);
            Assert.fail('expected a SupplyGraphException');
        } catch (SupplyGraphClient.SupplyGraphException e) {
            Assert.isTrue(e.getMessage().contains('unexpected body'), e.getMessage());
        }
    }

    @IsTest
    static void unreachableHostIsAFailureWithoutStatus() {
        SupplyGraphMock mock = SupplyGraphMock.install();
        mock.unreachable = true;
        try {
            new SupplyGraphClient().getCompanyRisk(SupplyGraphMock.CLEAN_LEI);
            Assert.fail('expected a SupplyGraphException');
        } catch (SupplyGraphClient.SupplyGraphException e) {
            Assert.isNull(e.statusCode);
            Assert.isTrue(e.getMessage().startsWith('SupplyGraph unreachable'), e.getMessage());
        }
    }

    @IsTest
    static void searchEncodesTheQueryAndBoundsTheLimit() {
        SupplyGraphMock mock = SupplyGraphMock.install();
        List<SupplyGraphClient.CompanyMatch> hits = new SupplyGraphClient().search('  ASML & Co ', 500);
        Assert.areEqual('/api/search?q=ASML+%26+Co&limit=20', mock.requested[0]);
        Assert.areEqual(2, hits.size());
        Assert.areEqual(SupplyGraphMock.INHERITED_LEI, hits[0].lei);
        Assert.areEqual(0.083, hits[0].riskScore);
    }

    @IsTest
    static void searchRejectsAnEmptyQueryAndAMissingMatchList() {
        SupplyGraphMock mock = SupplyGraphMock.install();
        try {
            new SupplyGraphClient().search('  ', null);
            Assert.fail('expected a failure for an empty query');
        } catch (SupplyGraphClient.SupplyGraphException e) {
            Assert.isTrue(mock.requested.isEmpty());
        }
        mock.forcedStatus = 200;
        mock.forcedBody = '{"query": "x"}';
        try {
            new SupplyGraphClient().search('x', 0);
            Assert.fail('expected a failure for a body without matches');
        } catch (SupplyGraphClient.SupplyGraphException e) {
            Assert.isTrue(mock.requested[0].endsWith('&limit=1'), 'limit is at least 1');
        }
    }

    @IsTest
    static void detailFallsBackForEmptyAndNonStringBodies() {
        Assert.areEqual('(empty body)', SupplyGraphClient.detail(''));
        Assert.areEqual('{"detail": [1]}', SupplyGraphClient.detail('{"detail": [1]}'));
        Assert.areEqual('boom', SupplyGraphClient.detail('{"detail": "boom"}'));
    }

    @IsTest
    static void toDecimalHandlesEveryJsonNumberType() {
        Assert.areEqual(0.000, CompanyRisk.toDecimal(null));
        Assert.areEqual(1.000, CompanyRisk.toDecimal(1));
        Assert.areEqual(3.000, CompanyRisk.toDecimal(3L));
        Assert.areEqual(0.125, CompanyRisk.toDecimal(0.1245));
        Assert.areEqual(0.500, CompanyRisk.toDecimal(Double.valueOf('0.5')));
        Assert.areEqual(2.000, CompanyRisk.toDecimal('2'));
    }

    @IsTest
    static void companyWithoutARiskRowScoresZero() {
        CompanyRisk r = CompanyRisk.fromCompany(
            (Map<String, Object>) JSON.deserializeUntyped('{"ref": "lei:X", "name": "No risk row", "risk": null}')
        );
        Assert.isTrue(r.score == 0, String.valueOf(r.score));
        Assert.isFalse(r.sanctioned);
        Assert.areEqual('X', r.lei);
    }

    @IsTest
    static void explanationsAreCapped() {
        List<String> drivers = new List<String>();
        for (Integer i = 0; i < CompanyRisk.MAX_EXPLANATIONS + 3; i++) {
            drivers.add('{"signal": "DISRUPTION", "detail": "event ' + i + '", "value": 0.0' + (i + 1) + ', "hops": 0}');
        }
        CompanyRisk r = CompanyRisk.fromCompany(
            (Map<String, Object>) JSON.deserializeUntyped(
                '{"ref": "lei:X", "risk": {"score": 0.3, "own": 0.3, "inherited": 0, "drivers": [' +
                String.join(drivers, ',') + ']}}'
            )
        );
        Assert.areEqual(CompanyRisk.MAX_EXPLANATIONS, r.explanations.size());
        Assert.isTrue(r.topDetail.contains('event 7'), 'the top driver is found even past the cap: ' + r.topDetail);
    }
}
